"""The UserPromptSubmit recall, as ONE implementation with two callers.

  - kg_recall_service.py keeps this module imported in a resident process and
    serves it over 127.0.0.1, so a prompt pays an HTTP round trip instead of a
    Python start plus `import kg_cli' (0.95-1.35s measured, of a 2.0-2.3s
    hook from Windows: httpx import ~0.65s, two SSL contexts 0.13-0.36s).
  - `kg prompt-hook' runs it in a fresh process: the fallback for when the
    service is not answering (WSL just booted, unit stopped, unit broken).

One implementation rather than a Python service beside the old shell hook,
because "the service prints exactly what the hook printed" is otherwise a
promise two programs in two languages keep by hand. The shell hook still does
the parts that must not cost a Python start -- dropping slash commands and
short prompts, honouring an open breaker -- and backstops this module's own
deadline with `timeout'; everything that touches a backend is here.

Behaviour relative to the hook this replaced (modules/claude-kg/default.nix):

  - No /api/tags probe before the recall. It cost a round trip on every
    prompt to learn what the recall's own failure already says: kg_server's
    5s connect timeout bounds an absent embedder, and the exception names the
    backend. The probe's real job -- a missing model is a HARD failure, a
    timeout is not -- is done by classifying that exception (see _classify).
  - depth 0, not 1. The hook reads only `.seeds'; the depth-1 graph
    expansion cost 0.25-0.3s of Qdrant scrolls whose result was discarded.
  - The query is the prompt's first MAX_QUERY_CHARS characters. nomic-embed
    truncates at 2048 tokens anyway, and a 2048-token embed costs ~1.7s
    against 0.15-0.2s for a short one; the head of a prompt is what it is
    about. It also keeps a pasted log out of argv, where the old hook's
    `kg recall "$prompt"' would have hit the kernel's 128 KiB per-argument
    limit and failed outright.
  - An unreachable embedder is ONE strike, not two, and an embedder whose
    unit is still `activating' is no strike at all. After a WSL boot Ollama
    takes a while to bind its port; the old probe called that a hard outage
    and paused recall for the whole cooldown, five minutes after every boot.

The breaker stamp is the shell hooks' file, in their format
("<epoch> <strikes> <reason>"): the session-start hook reads what this writes.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import threading
import time

import httpx

import kg_server as kg

MAX_QUERY_CHARS = int(os.environ.get("KG_RECALL_MAX_CHARS", "1000"))
RECALL_LIMIT = 5
DIGEST_ITEMS = 4
DIGEST_CHARS = 200


# --------------------------------------------------------------------------- #
# breaker -- same file, same format, same rules as `breaker' in default.nix
# --------------------------------------------------------------------------- #
def _breaker_file() -> str:
    cache = os.environ.get("XDG_CACHE_HOME") or os.path.join(os.environ.get("HOME") or "/tmp", ".cache")
    return os.path.join(cache, "claude-kg", "read-hook-breaker")


class Breaker:
    def __init__(self, cooldown: int):
        self.cooldown = cooldown
        self.file = _breaker_file()
        self.strikes = 0
        self.left = 0
        self.reason = ""
        try:
            with open(self.file, encoding="utf-8", errors="replace") as f:
                line = f.readline()
        except OSError:
            return
        parts = line.rstrip("\n").split(" ", 2)
        if len(parts) < 2 or not parts[0].isdigit() or not parts[1].isdigit():
            return
        age = int(time.time()) - int(parts[0])
        if 0 <= age < cooldown:
            self.strikes = int(parts[1])
            self.left = cooldown - age
            self.reason = (parts[2] if len(parts) > 2 else "") or "unknown failure"

    @property
    def open(self) -> bool:
        return self.strikes >= 2

    def consequence(self, n: int) -> str:
        if self.strikes + n >= 2:
            return f"pausing recall for {self.cooldown}s"
        return "will retry next time"

    def strike(self, n: int, reason: str) -> None:
        # Best-effort, like the shell's: a full or read-only cache costs the
        # breaker, never the hook.
        reason = reason.replace("\n", " ").replace("\t", " ")[:200]
        try:
            d = os.path.dirname(self.file)
            os.makedirs(d, exist_ok=True)
            tmp = f"{self.file}.{os.getpid()}.{threading.get_ident()}"
            with open(tmp, "w", encoding="utf-8") as f:
                f.write(f"{int(time.time())} {self.strikes + n} {reason}\n")
            os.replace(tmp, self.file)
        except OSError:
            pass

    def clear(self) -> None:
        try:
            os.remove(self.file)
        except OSError:
            pass


# --------------------------------------------------------------------------- #
# the digest -- byte-for-byte what the shell hook's jq printed
# --------------------------------------------------------------------------- #
def format_digest(recall: dict) -> str:
    """Python spelling of the old hook's
        jq -r '[.seeds[]? | "- " + .name + ": " + ((.observations[0].text // "") | .[0:200])]
               | .[0:4] | join("\\n")'
    tests/test_prompt_hook.py runs that jq program on the same fixtures and
    requires identical output."""
    lines = []
    for s in (recall.get("seeds") or [])[:DIGEST_ITEMS]:
        obs = s.get("observations") or []
        first = obs[0] if obs else None
        text = first.get("text") if isinstance(first, dict) else None
        if not isinstance(text, str):
            text = ""
        lines.append(f"- {s.get('name') or ''}: {text[:DIGEST_CHARS]}")
    # The shell took jq's output through $(...), which drops EVERY trailing
    # newline -- including ones inside the last observation's text. Caught
    # by the parity test, not by reading.
    return "\n".join(lines).rstrip("\n")


def render(recall: dict) -> str:
    digest = format_digest(recall)
    if not digest:
        return ""
    return ("<knowledge-graph recall: prior memory relevant to this prompt>\n"
            f"{digest}\n</knowledge-graph>\n")


# --------------------------------------------------------------------------- #
# the run
# --------------------------------------------------------------------------- #
def prompt_of(raw: str | bytes) -> str | None:
    """The prompt worth a recall, or None. Mirrors the shell filter: the
    hook's `$(jq -r .prompt)' dropped trailing newlines, slash commands and
    anything under 12 characters cost nothing."""
    try:
        d = json.loads(raw)
    except (ValueError, TypeError):
        return None
    p = d.get("prompt") if isinstance(d, dict) else None
    if not isinstance(p, str):
        return None
    p = p.rstrip("\n")
    if not p or p.startswith("/") or len(p) < 12:
        return None
    return p


def ollama_activating() -> bool:
    """True when the ollama user unit is still starting. Best-effort: no
    systemctl, no user bus, or anything odd means "not known to be starting"."""
    exe = shutil.which("systemctl")
    if not exe:
        return False
    try:
        r = subprocess.run([exe, "--user", "is-active", "ollama"], capture_output=True,
                           text=True, timeout=1)
    except (OSError, subprocess.SubprocessError):
        return False
    return r.stdout.strip() == "activating"


STARTING = ("claude-kg: embedder still starting (the ollama unit is activating) - no recall "
            "this turn, nothing counted against it; recall resumes once it is up.\n")


def _classify(exc: BaseException, br: Breaker) -> tuple[int, str]:
    """(strikes, stderr line) for a recall that raised."""
    if isinstance(exc, httpx.HTTPError):
        try:
            url = str(exc.request.url)
        except RuntimeError:
            url = ""
        diag = _diagnose(exc)
        if url.startswith(kg.OLLAMA_URL):
            if isinstance(exc, (httpx.ConnectError, httpx.ConnectTimeout)):
                return 1, (f"claude-kg: embedder UNREACHABLE at {kg.OLLAMA_URL} - no recall this turn, "
                           f"{br.consequence(1)}. Fix: systemctl --user start ollama. [{diag}]\n")
            if isinstance(exc, httpx.HTTPStatusError) and exc.response.status_code == 404:
                return 2, (f'claude-kg: embedder at {kg.OLLAMA_URL} is up but has no "{kg.EMBED_MODEL}" '
                           f"model - no recall for {br.cooldown}s. Fix: ollama pull {kg.EMBED_MODEL}\n")
        return 2, f"claude-kg: recall FAILED - no recall for {br.cooldown}s: {diag[:300]}\n"
    return 2, (f"claude-kg: recall FAILED - no recall for {br.cooldown}s: "
               f"{type(exc).__name__}: {str(exc)[:300]}\n")


def _diagnose(exc: httpx.HTTPError) -> str:
    import kg_cli  # deferred: kg_cli imports this module
    return kg_cli._diagnose(exc)


def _reason(line: str) -> str:
    # The stamp's reason: the line without its "claude-kg: " prefix.
    return line.strip().removeprefix("claude-kg: ")


def run(raw: str | bytes, budget: int, deadline: float, cooldown: int) -> tuple[int, str, str]:
    """(exit code, stdout, stderr) for one UserPromptSubmit payload.

    `deadline' is a time.time() value; the recall gets what is left of it.
    `budget' is only the number the timeout message quotes.
    Never 2: for UserPromptSubmit that BLOCKS the user's prompt.
    """
    prompt = prompt_of(raw)
    if prompt is None:
        return 0, "", ""
    br = Breaker(cooldown)
    if br.open:
        return 1, "", (f"claude-kg: recall paused for {br.left}s more after: {br.reason} - no recall "
                       f"this turn. Retry now: rm {br.file}\n")
    if ollama_activating():
        return 1, "", STARTING

    box: dict = {}

    def work():
        try:
            box["ok"] = kg.kg_recall(prompt[:MAX_QUERY_CHARS], RECALL_LIMIT, 0)
        except BaseException as e:  # noqa: BLE001 -- every failure is reported
            box["err"] = e

    t = threading.Thread(target=work, daemon=True)
    t.start()
    t.join(max(0.0, deadline - time.time()))
    if t.is_alive():
        line = (f"claude-kg: recall did not finish inside the {budget}s budget - no recall this "
                f"turn, {br.consequence(1)}.\n")
        br.strike(1, f"recall exceeded the {budget}s budget")
        return 1, "", line
    if "err" in box:
        if ollama_activating():
            return 1, "", STARTING
        strikes, line = _classify(box["err"], br)
        br.strike(strikes, _reason(line))
        return 1, "", line
    br.clear()
    return 0, render(box["ok"]), ""


def cli(argv: list[str]) -> None:
    """`kg prompt-hook DEADLINE_MS BUDGET COOLDOWN' -- payload on stdin.

    Exits with os._exit: a recall cut off by the deadline is still running in
    a daemon thread, and an ordinary exit would wait on its httpx call."""
    deadline = int(argv[0]) / 1000.0
    budget, cooldown = int(argv[1]), int(argv[2])
    rc, out, err = run(sys.stdin.buffer.read(), budget, deadline, cooldown)
    # Bytes, not text: a hook launched by wsl.exe has no locale, and the
    # digest is whatever the graph holds.
    sys.stdout.buffer.write(out.encode("utf-8"))
    sys.stderr.buffer.write(err.encode("utf-8"))
    sys.stdout.flush()
    sys.stderr.flush()
    os._exit(rc)
