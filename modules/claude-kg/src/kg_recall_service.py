"""Resident UserPromptSubmit recall: kg_hook.run behind 127.0.0.1.

Why a resident process. From Windows the prompt hook measured 2.0-2.3s warm,
and less than a third of that was the recall: ~0.78s was the wsl.exe crossing
and 0.95-1.35s was a fresh Python importing kg_cli (httpx alone ~0.65s, its
two SSL contexts 0.13-0.36s). This process pays the import once, keeps both
httpx clients and their keep-alive connections warm, and is reached from
Windows by curl.exe over mirrored networking (10-25ms to a 127.0.0.1
listener), so neither cost recurs per prompt.

Protocol, chosen so the Windows side needs nothing but curl and bash:

  POST /recall   body: the UserPromptSubmit JSON, exactly as Claude Code sent it
    200          body is the hook's stdout (possibly empty); the hook exits 0
    503          body is the hook's stderr line; the hook exits 1 (reported,
                 never blocking -- exit 2 would block the prompt)
  GET /health    200 "ok"

Anything else, including no answer at all, is the caller's to handle: the
Windows wrapper and kg-prompt-recall-hook fall back to running kg_hook in a
fresh process when nothing accepted the connection.

Loopback only, and no override: this answers with the contents of the
knowledge graph, and under mirrored networking a wildcard bind is the Windows
host's LAN interface too (see the Qdrant unit in modules/claude-kg/default.nix).

Config (env): KG_RECALL_PORT (required), KG_RECALL_BUDGET seconds per request,
KG_BREAKER_COOLDOWN seconds; plus kg_server's QDRANT_URL / OLLAMA_URL / ...
"""
from __future__ import annotations

import http.server
import os
import sys
import time

import kg_hook

PORT = int(os.environ["KG_RECALL_PORT"])
BUDGET = int(os.environ.get("KG_RECALL_BUDGET", "4"))
COOLDOWN = int(os.environ.get("KG_BREAKER_COOLDOWN", "300"))
# A UserPromptSubmit payload is the prompt plus a few paths. 8 MiB is far past
# any prompt and still refuses a runaway body before it is buffered.
MAX_BODY = 8 << 20


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):  # one journal line per prompt is noise
        pass

    def _send(self, code: int, body: str) -> None:
        data = body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/health":
            return self._send(200, "ok")
        self._send(404, "not found\n")

    def do_POST(self):
        if self.path != "/recall":
            return self._send(404, "not found\n")
        try:
            n = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            n = -1
        if n < 0 or n > MAX_BODY:
            return self._send(413, "payload too large\n")
        raw = self.rfile.read(n)
        # The deadline starts when the request is read, so the caller's
        # --max-time (budget + 1s) always outlasts it.
        rc, out, err = kg_hook.run(raw, BUDGET, time.time() + BUDGET, COOLDOWN)
        if rc == 0:
            self._send(200, out)
        else:
            self._send(503, err)


def main() -> None:
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    srv.daemon_threads = True
    print(f"kg-recall-service: listening on 127.0.0.1:{srv.server_address[1]} "
          f"(budget {BUDGET}s, breaker cooldown {COOLDOWN}s)", file=sys.stderr, flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
