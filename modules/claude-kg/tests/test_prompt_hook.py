"""kg_hook: the UserPromptSubmit recall shared by kg-recall-service and the
fallback hook.

Pins:
  - the digest is byte-for-byte what the old shell hook's jq printed (run
    against jq itself, KG_TEST_JQ, on the same fixtures);
  - the recall asks for depth 0 and at most MAX_QUERY_CHARS of the prompt;
  - the breaker rules: a timeout or an unreachable embedder is ONE strike, a
    missing model or a Qdrant failure is two, an `activating' ollama unit is
    none, success clears the stamp, and an open breaker asks nothing;
  - nothing ever exits 2, which would block the user's prompt.
"""
import json
import os
import subprocess
import tempfile
import threading
import time
import unittest
from unittest import mock

import httpx

import kg_hook
import kg_server as kg

OLD_JQ = ('[.seeds[]? | "- " + .name + ": " + ((.observations[0].text // "") | .[0:200])]'
          ' | .[0:4] | join("\\n")')

FIXTURES = [
    {"seeds": []},
    {"seeds": [{"name": "a", "observations": [{"text": "short"}]}]},
    {"seeds": [{"name": "x" + str(i), "observations": [{"text": "t" * (150 + 30 * i)}]}
               for i in range(6)]},
    {"seeds": [{"name": "unicodé", "observations": [{"text": "日本語のテキスト" * 40}]}]},
    {"seeds": [{"name": "no-obs", "observations": []},
               {"name": "null-text", "observations": [{"text": None}]},
               {"name": "no-text", "observations": [{"ts": "x"}]}]},
    {"seeds": [{"name": "nl", "observations": [{"text": "line1\nline2\n"}]}]},
]


def _payload(prompt):
    return json.dumps({"prompt": prompt, "session_id": "s"}).encode()


class Digest(unittest.TestCase):
    @unittest.skipUnless(os.environ.get("KG_TEST_JQ"), "KG_TEST_JQ not set")
    def test_matches_the_old_jq_digest(self):
        for fx in FIXTURES:
            want = subprocess.run([os.environ["KG_TEST_JQ"], "-r", OLD_JQ],
                                  input=json.dumps(fx).encode(), capture_output=True,
                                  check=True).stdout.decode()
            # The shell took it through $(...), which drops trailing newlines.
            self.assertEqual(kg_hook.format_digest(fx), want.rstrip("\n"), fx)

    def test_render_frames_or_stays_silent(self):
        self.assertEqual(kg_hook.render({"seeds": []}), "")
        self.assertEqual(kg_hook.render(FIXTURES[1]),
                         "<knowledge-graph recall: prior memory relevant to this prompt>\n"
                         "- a: short\n</knowledge-graph>\n")


class Run(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.env = mock.patch.dict(os.environ, {"XDG_CACHE_HOME": self.tmp.name})
        self.env.start()
        self.act = mock.patch.object(kg_hook, "ollama_activating", lambda: False)
        self.act.start()
        self.stamp = os.path.join(self.tmp.name, "claude-kg", "read-hook-breaker")

    def tearDown(self):
        self.act.stop()
        self.env.stop()
        self.tmp.cleanup()

    def strikes(self):
        if not os.path.exists(self.stamp):
            return 0
        return int(open(self.stamp).read().split()[1])

    def go(self, prompt="what do we know about the recall hook", budget=4, secs=2.0):
        return kg_hook.run(_payload(prompt), budget, time.time() + secs, 300)

    def test_filters_cost_nothing(self):
        with mock.patch.object(kg, "kg_recall", side_effect=AssertionError("asked")):
            for p in ["", "/compact now please", "too short", "\n\n"]:
                self.assertEqual(self.go(p), (0, "", ""), p)
            self.assertEqual(kg_hook.run(b"not json", 4, time.time() + 1, 300), (0, "", ""))

    def test_depth_zero_and_truncated_query(self):
        seen = []

        def recall(q, limit, depth):
            seen.append((q, limit, depth))
            return FIXTURES[1]

        with mock.patch.object(kg, "kg_recall", recall):
            rc, out, err = self.go("p" * 5000 + "\n\n")
        self.assertEqual(rc, 0)
        self.assertIn("- a: short", out)
        self.assertEqual(seen, [("p" * kg_hook.MAX_QUERY_CHARS, 5, 0)])

    def test_success_clears_the_stamp(self):
        os.makedirs(os.path.dirname(self.stamp))
        open(self.stamp, "w").write(f"{int(time.time())} 1 earlier timeout\n")
        with mock.patch.object(kg, "kg_recall", lambda *a: {"seeds": []}):
            self.assertEqual(self.go(), (0, "", ""))
        self.assertFalse(os.path.exists(self.stamp))

    def test_timeout_is_one_strike(self):
        gate = threading.Event()
        with mock.patch.object(kg, "kg_recall", lambda *a: gate.wait(5)):
            t0 = time.time()
            rc, out, err = self.go(secs=0.3)
        gate.set()
        self.assertLess(time.time() - t0, 2)
        self.assertEqual((rc, out), (1, ""))
        self.assertIn("did not finish inside the 4s budget", err)
        self.assertEqual(self.strikes(), 1)

    def _raise(self, exc):
        def f(*a):
            raise exc
        return mock.patch.object(kg, "kg_recall", f)

    def test_unreachable_embedder_is_one_strike(self):
        req = httpx.Request("POST", kg.OLLAMA_URL + "/api/embed")
        with self._raise(httpx.ConnectError("refused", request=req)):
            rc, _, err = self.go()
        self.assertEqual(rc, 1)
        self.assertIn("embedder UNREACHABLE", err)
        self.assertEqual(self.strikes(), 1)

    def test_missing_model_is_two_strikes(self):
        req = httpx.Request("POST", kg.OLLAMA_URL + "/api/embed")
        resp = httpx.Response(404, request=req, text='{"error":"model not found"}')
        with self._raise(httpx.HTTPStatusError("404", request=req, response=resp)):
            rc, _, err = self.go()
        self.assertEqual(rc, 1)
        self.assertIn("ollama pull", err)
        self.assertEqual(self.strikes(), 2)

    def test_qdrant_down_is_two_strikes(self):
        req = httpx.Request("GET", kg.QDRANT_URL + "/collections")
        with self._raise(httpx.ConnectError("refused", request=req)):
            rc, _, err = self.go()
        self.assertEqual(rc, 1)
        self.assertIn("recall FAILED", err)
        self.assertIn("Qdrant", err)
        self.assertEqual(self.strikes(), 2)

    def test_activating_embedder_is_no_strike(self):
        self.act.stop()
        with mock.patch.object(kg_hook, "ollama_activating", lambda: True), \
             mock.patch.object(kg, "kg_recall", side_effect=AssertionError("asked")):
            rc, _, err = self.go()
        self.act.start()
        self.assertEqual(rc, 1)
        self.assertIn("still starting", err)
        self.assertEqual(self.strikes(), 0)

    def test_open_breaker_asks_nothing(self):
        os.makedirs(os.path.dirname(self.stamp))
        open(self.stamp, "w").write(f"{int(time.time())} 2 qdrant unreachable\n")
        with mock.patch.object(kg, "kg_recall", side_effect=AssertionError("asked")):
            rc, out, err = self.go()
        self.assertEqual((rc, out), (1, ""))
        self.assertIn("recall paused for", err)
        self.assertIn("qdrant unreachable", err)


if __name__ == "__main__":
    unittest.main()
