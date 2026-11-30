"""The recall path's latency guards: a resident embedder, an mcp-free CLI, and
failures that name their backend.

Each test pins one cause of the 2026-11 recall timeouts (see the comments on
kg_server._embed, kg_server._tool and kg_server.CONNECT_TIMEOUT):

  - every embed request asks Ollama to keep the model loaded forever, because a
    cold load here overruns the hook's 45s ceiling and a killed client aborts
    the load, so the next prompt starts from zero again;
  - `import kg_cli` (what every `kg recall` pays) does not import the MCP SDK,
    which cost 2-4s per prompt -- while the MCP server still registers every
    tool;
  - a backend failure reaches the hook's 300-byte stderr window as one line
    that says which backend, not as the head of a traceback.
"""
import asyncio
import contextlib
import io
import os
import subprocess
import sys
import unittest
from unittest import mock

import httpx

import kg_cli
import kg_server as kg


class _Resp:
    def raise_for_status(self):
        pass

    def json(self):
        return {"embeddings": [[0.0, 1.0]]}


class ResidentEmbedder(unittest.TestCase):
    def test_every_embed_pins_the_model_resident(self):
        sent = []

        def post(url, json):
            sent.append((url, json))
            return _Resp()

        with mock.patch.object(kg._embed_http, "post", post):
            kg._embed("q", "query")
            kg._embed("d", "document")
        self.assertEqual(len(sent), 2)
        for url, body in sent:
            self.assertTrue(url.endswith("/api/embed"), url)
            # A JSON number, not the string "-1": -1 means "never unload".
            self.assertIs(type(body["keep_alive"]), int)
            self.assertEqual(body["keep_alive"], -1)

    def test_default_is_forever(self):
        self.assertEqual(kg.EMBED_KEEP_ALIVE, -1)

    def test_keep_alive_parsing(self):
        self.assertEqual(kg._keep_alive("-1"), -1)
        self.assertEqual(kg._keep_alive("300"), 300)
        self.assertEqual(kg._keep_alive("30m"), "30m")

    def test_backends_have_short_connect_timeouts(self):
        # Under WSL2 an unbound localhost port hangs ~123s instead of refusing.
        for client in (kg._http, kg._embed_http):
            self.assertLessEqual(client.timeout.connect, 10.0)


class CliDoesNotLoadMcp(unittest.TestCase):
    def test_import_kg_cli_leaves_mcp_unloaded(self):
        code = ("import sys, kg_cli\n"
                "bad = sorted(m for m in sys.modules if m == 'mcp' or m.startswith('mcp.'))\n"
                "print(','.join(bad))\n")
        out = subprocess.run([sys.executable, "-c", code], capture_output=True,
                             text=True, env=os.environ.copy(), check=True)
        self.assertEqual(out.stdout.strip(), "",
                         "importing kg_cli loaded the MCP SDK: " + out.stdout.strip())

    def test_server_registers_every_tool(self):
        names = {t.name for t in asyncio.run(kg.mcp.list_tools())}
        self.assertEqual(names, {fn.__name__ for fn in kg._TOOLS})
        self.assertIn("kg_recall", names)
        self.assertGreaterEqual(len(names), 14)


class CliNamesTheFailedBackend(unittest.TestCase):
    def _run(self, argv):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            rc = kg_cli.main(argv)
        return rc, err.getvalue()

    def test_qdrant_connect_timeout(self):
        exc = httpx.ConnectTimeout(
            "timed out", request=httpx.Request("GET", kg.QDRANT_URL + "/collections"))
        with mock.patch.object(kg, "_init_done", False), \
                mock.patch.object(kg, "_q", side_effect=exc):
            rc, err = self._run(["stats"])
        self.assertEqual(rc, 1)
        self.assertEqual(err.count("\n"), 1, err)
        self.assertIn("Qdrant", err)
        self.assertIn("did not accept a connection", err)
        self.assertNotIn("Traceback", err)

    def test_embedder_stall(self):
        exc = httpx.ReadTimeout(
            "timed out", request=httpx.Request("POST", kg.OLLAMA_URL + "/api/embed"))
        with mock.patch.object(kg, "_init_done", True), \
                mock.patch.object(kg._embed_http, "post", side_effect=exc):
            rc, err = self._run(["recall", "anything at all"])
        self.assertEqual(rc, 1)
        self.assertEqual(err.count("\n"), 1, err)
        self.assertIn("embedder", err)
        self.assertIn(kg.EMBED_MODEL, err)
        self.assertLess(len(err), 300)


if __name__ == "__main__":
    unittest.main()
