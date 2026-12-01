#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.10"
# dependencies = ["mcp>=2,<3", "httpx>=0.27.0"]
# ///
"""Terminal CLI for browsing/editing the claude-kg graph outside of Claude.

Usage (via the `kg` wrapper on PATH, or `uv run kg_cli.py`):
  kg stats
  kg recall "<query>" [limit] [depth]
  kg search "<query>" [limit]
  kg docs "<query>" [limit]
  kg get "<name>"
  kg list [type]
  kg add "<name>" "<fact>" ["<fact2>" ...]
  kg relate "<source>" "<relation>" "<target>"
  kg dupes [threshold]
  kg merge "<source>" "<target>"
  kg delete "<name>"
  kg forget "<name>" "<substring>" ["<substring2>" ...]
  kg prompt-hook DEADLINE_MS BUDGET COOLDOWN   (UserPromptSubmit JSON on stdin)
"""
import json
import sys

import httpx

import kg_server as kg


def _pp(obj):
    print(json.dumps(obj, indent=2, ensure_ascii=False))


def _diagnose(exc: httpx.HTTPError) -> str:
    """One line naming the backend that failed and how.

    The recall hooks surface the first 300 bytes of this program's stderr. A
    Python traceback spends all 300 on "Traceback (most recent call last):
    File /nix/store/..." and never reaches the exception, so a dead Qdrant, a
    stalled embedder and a missing model all read the same. This line is what
    the user sees instead.
    """
    try:
        url = str(exc.request.url)
    except RuntimeError:  # an HTTPError raised without a request attached
        url = ""
    if url.startswith(kg.OLLAMA_URL):
        backend = f"embedder (Ollama, {kg.OLLAMA_URL}, model {kg.EMBED_MODEL})"
    elif url.startswith(kg.QDRANT_URL):
        backend = f"Qdrant ({kg.QDRANT_URL})"
    else:
        backend = url or "backend"
    if isinstance(exc, httpx.ConnectTimeout):
        how = f"did not accept a connection within {kg.CONNECT_TIMEOUT:g}s"
    elif isinstance(exc, httpx.TimeoutException):
        how = "accepted the connection, then did not answer in time"
    elif isinstance(exc, httpx.HTTPStatusError):
        body = exc.response.text.strip().replace("\n", " ")[:160]
        how = f"answered HTTP {exc.response.status_code}: {body}"
    else:
        how = f"failed: {type(exc).__name__}: {exc}"
    return f"claude-kg: {backend} {how}"


def main(argv: list[str]) -> int:
    try:
        return _run(argv)
    except httpx.HTTPError as exc:
        print(_diagnose(exc), file=sys.stderr)
        return 1


def _run(argv: list[str]) -> int:
    if not argv:
        print(__doc__)
        return 1
    cmd, rest = argv[0], argv[1:]
    if cmd == "prompt-hook":
        # kg-prompt-recall-hook's fallback when kg-recall-service is not
        # answering; reports and exits on its own (see kg_hook.cli).
        import kg_hook
        kg_hook.cli(rest)
    if cmd == "stats":
        _pp(kg.kg_stats())
    elif cmd == "recall":
        _pp(kg.kg_recall(rest[0], int(rest[1]) if len(rest) > 1 else 5,
                         int(rest[2]) if len(rest) > 2 else 1))
    elif cmd == "search":
        _pp(kg.kg_search(rest[0], int(rest[1]) if len(rest) > 1 else 5))
    elif cmd == "docs":
        _pp(kg.kg_search_documents(rest[0], int(rest[1]) if len(rest) > 1 else 5))
    elif cmd == "get":
        _pp(kg.kg_get(rest[0]))
    elif cmd == "list":
        flt = {"must": [kg._match("type", rest[0])]} if rest else None
        names = sorted(p["name"] for p in kg._scroll(kg.ENTITIES, flt))
        for n in names:
            print(n)
        print(f"\n{len(names)} entit{'y' if len(names)==1 else 'ies'}")
    elif cmd == "add":
        print(kg.kg_add_observations(rest[0], rest[1:], source="cli"))
    elif cmd == "relate":
        print(kg.kg_relate(rest[0], rest[1], rest[2]))
    elif cmd == "dupes":
        _pp(kg.kg_find_duplicates(float(rest[0]) if rest else 0.92))
    elif cmd == "merge":
        print(kg.kg_merge(rest[0], rest[1]))
    elif cmd == "delete":
        print(kg.kg_delete_entity(rest[0]))
    elif cmd == "forget":
        print(kg.kg_forget_observations(rest[0], rest[1:]))
    else:
        print(f"unknown command: {cmd}\n{__doc__}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
