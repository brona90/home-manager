# claude-kg

A local, offline knowledge-graph "shared memory" for every Claude Code session on this
machine, plus auto-capture of durable facts at session end. Managed declaratively here;
enabled via `my.claudeKg.enable` (set on the WSL host). The module also takes
`my.claudeKg.image` (default: a `qdrant/qdrant@sha256:` digest pin) and `my.claudeKg.dockerBin`
(default `/usr/bin/docker`).

## Pieces

- **`package.nix`** — builds a pure `python3.withPackages [mcp httpx]` env (no `uv`) and
  installs to `$PATH`:
  - `kg-server` — the MCP server (entities/relations/documents over Qdrant).
  - `kg` — terminal CLI (`kg stats|recall|search|docs|get|list|add|relate|dupes|merge|delete|forget`).
  - `kg-capture` — local-model fact extractor (Ollama).
  - `kg-capture-hook` — the SessionEnd hook (local backend by default).
  - `kg-snapshot` — Qdrant snapshot + prune (run by the timer).
  - `kg-seed`, `kg-reembed` — maintenance helpers.
  `default.nix` additionally installs three wrappers so the hooks have stable
  names in the home-path bin directory the Windows side crosses into
  (`~/.local/state/home-manager/gcroots/current-home/home-path/bin`, not
  `~/.nix-profile/bin`, which is briefly empty during every switch):
  `kg-session-start-hook`, `kg-prompt-recall-hook`,
  and `kg-capture-hook-win` — the last exists because Claude Code on Windows
  hands the hook a `C:\...` transcript path.
- **`claude-md-section.md`** — the text merged into `~/.claude/CLAUDE.md`, so every
  session is told the graph exists and how to reach it.
- **`default.nix`** — the module:
  - registers `kg-server` via `my.claudeCode.mcpServers.claude-kg`, and wires all four
    Claude Code surfaces (merged into `~/.claude.json` by claude-code):
    `sessionEndCommands` → `kg-capture-hook` (the write side),
    `sessionStartCommands` → `kg-session-start-hook`,
    `userPromptSubmitCommands` → `kg-prompt-recall-hook`, and
    `claudeMdSections` from `claude-md-section.md`. The last two are the READ side:
    they are why prior memory shows up in a session without anyone asking for it.
  - bounds the two read-side hooks by a total deadline each —
    `my.claudeKg.promptBudget` (6s) and `my.claudeKg.sessionStartBudget` (8s) —
    from which their Claude Code timeouts are derived. `resume`/`fork` session
    starts only probe the embedder; `compact` does nothing. After a hard backend
    failure, or two recall timeouts in a row, both hooks skip the backends for
    `my.claudeKg.breakerCooldown` (300s) and print a one-line notice instead;
    `rm ~/.cache/claude-kg/read-hook-breaker` ends that early. `checks/ollama.nix` (`kg-read-hooks-stay-in-budget`) runs
    both hooks against a stalling fake backend to hold them to it.
  - runs **Qdrant** as a `systemd --user` service (`qdrant.service`).
  - runs a daily snapshot via `kg-snapshot.service` + `.timer` (03:17).
- **`src/`** — the Python/shell sources.

## Runtime layout (not in the nix store — mutable state)

- `~/.local/share/claude-kg/qdrant` — Qdrant storage (the graph).
- `~/.local/share/claude-kg/snapshots` — snapshots.
- `~/.local/share/claude-kg/{capture,snapshot}.log` — logs.

## Dependencies

- Docker (system daemon) — Qdrant container.
- Ollama on `:11434` with `nomic-embed-text` (embeddings) and `qwen2.5:7b` (local
  capture). These are not nix-managed; install/pull separately.

## Operating

```bash
systemctl --user status qdrant kg-snapshot.timer
systemctl --user restart qdrant
kg stats
journalctl --user -u qdrant -f
tail -f ~/.local/share/claude-kg/capture.log
```

Capture backend: `CLAUDE_KG_CAPTURE_BACKEND=local` (default, free, local Ollama) or
`claude` (headless Claude, higher quality, costs tokens).

The local backend runs a **secret filter**. It redacts private-key blocks, age
identities, GitHub, AWS and Anthropic keys, and high-entropy tokens from the
transcript before extraction, then drops any extracted fact that still contains
one. Each hit is a `secret-filter:` line in `capture.log`, giving the pattern name
and count, never the text. The `claude` backend does NOT get this filter, because
it reads the raw transcript itself. The heuristic's limits are measured in
`src/capture_local.py`. Tests live in `tests/` and run in the package's
installCheck.

## Retraction (changing your mind)

Capture is **append-only** — `kg_add_observations` never removes facts, so a reversed
decision leaves the old observation alongside the new one (the newer timestamp wins on
recall, but the stale fact can still surface). To actually retract:

```bash
kg forget "<entity>" "<substring>" ["<substring2>" ...]   # drop matching observations, re-embed
kg delete "<entity>"                                       # remove the whole entity + edges
```

`kg forget` keeps the entity and re-embeds it from the surviving observations, so recall
stops returning the dropped facts. Matching is case-insensitive substring. There is no
automatic contradiction detection in the capture hook — retraction is deliberate.
