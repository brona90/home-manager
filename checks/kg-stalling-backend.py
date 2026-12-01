"""A backend that is up, answers its liveness questions, and then stalls.

Stands in for Ollama AND Qdrant at once for checks/ollama.nix
(kg-read-hooks-stay-in-budget). It is the exact shape of the failure that cost
45s on nearly every prompt for two weeks: the embedder answers the probe, so
nothing looks wrong, and the real work never comes back.

  GET  /api/tags                      -> a model list naming nomic-embed-text
  GET  /collections                   -> the three collections kg_server makes
  POST /collections/<c>/points/count  -> {"result": {"count": 3}}
  POST /api/embed, any other model    -> 404 "model not found", as Ollama does
  anything else                       -> read the request, then sleep STALL_S

/collections and the 404 exist since the prompt hook stopped probing
/api/tags (2026-12-01): it now learns of a missing model from the embed
itself, so the embed has to be reachable -- past kg_server's collection
check -- and has to answer for a model the server lacks the way the real one
does (measured that day: HTTP 404, {"error":"model \"x\" not found, try
pulling it first"}). The embed for the model it HAS still stalls, which is the
"backend answering, recall never coming back" case the guard is about.

Every request is appended to LOG_FILE as "<METHOD> <path>", so the guard can
tell "the hook skipped the backend" (no line) from "the hook asked and gave
up" (a line it did not wait out). The bound port is written to PORT_FILE via a
rename, so a reader never sees a half-written number.

Usage: python3 kg-stalling-backend.py PORT_FILE LOG_FILE
"""
import http.server
import json
import os
import sys
import time

STALL_S = 120
PORT_FILE, LOG_FILE = sys.argv[1], sys.argv[2]


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):  # keep the build log for the guard's own output
        pass

    def _json(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _handle(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        with open(LOG_FILE, "a") as f:
            f.write(f"{self.command} {self.path}\n")
        path = self.path.split("?")[0]
        if self.command == "GET" and path == "/api/tags":
            return self._json({"models": [{"name": "nomic-embed-text:latest"}]})
        if self.command == "GET" and path == "/collections":
            return self._json({"result": {"collections": [
                {"name": "entities"}, {"name": "relations"}, {"name": "documents"}]}})
        if self.command == "POST" and path.endswith("/points/count"):
            return self._json({"result": {"count": 3}, "status": "ok"})
        if self.command == "POST" and path == "/api/embed":
            try:
                model = json.loads(raw or b"{}").get("model", "")
            except ValueError:
                model = ""
            if model.split(":")[0] != "nomic-embed-text":
                return self._json({"error": f'model "{model}" not found, try pulling it first'}, 404)
        time.sleep(STALL_S)

    do_GET = do_POST = do_PUT = _handle


srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
srv.daemon_threads = True
with open(PORT_FILE + ".tmp", "w") as f:
    f.write(str(srv.server_address[1]))
os.rename(PORT_FILE + ".tmp", PORT_FILE)
srv.serve_forever()
