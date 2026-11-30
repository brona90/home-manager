# Guards on the embedder and on the hooks that depend on it.
#
# Every assertion here encodes a failure that already happened on this estate
# and cost real time to find. None of them is a style rule.
#
# NOTE for anyone editing these builders: nixpkgs' stdenv runs them under
# `set -eu -o pipefail`. That means `cmd | grep -q X && fail` ABORTS THE BUILD
# on the healthy path, because the short-circuited `&&` list exits non-zero,
# and that a command substitution whose pipeline contains a non-matching grep
# does the same. Every such spot below is written as `if ...; then fail; fi`
# or ends in `|| true` on purpose.
#
# Inputs, passed by checks/default.nix. Nothing in this file reads flake.nix's
# scope; if it is not in this list, it is not available here.
#   pkgs       -- `pkgsFor system` for the system being checked.
#   ollamaUnit -- the rendered systemd user unit for the Ollama server, taken
#                 from the BUILT home configuration rather than from module
#                 source, so the guard sees what activation would write.
#   kgHook     -- the built kg-prompt-recall-hook package, likewise, so the
#                 guard reads the script that actually gets installed.
#   ollamaModelsUnit -- the rendered ollama-models oneshot, likewise; its
#                 ExecStart is the built ollama-pull-models script.
#   residentModels   -- my.ollama.residentModels from the same configuration.
#
# Paths are relative to THIS file, so anything at the repo root reads `../`.
{
  pkgs,
  ollamaUnit,
  kgHook,
  ollamaModelsUnit,
  residentModels,
}: let
  unitEnv = builtins.concatStringsSep "\n" (ollamaUnit.Service.Environment or []);
in {
  # The vendor's hand-rolled /etc/systemd/system/ollama.service froze a snapshot
  # of an interactive shell's PATH into the unit. Measured on this box before
  # the module replaced it: 65 entries, 29 of them already dead -- the entire
  # mise install tree, /Docker/host/bin, and /mnt/c/Users/brona/.local/share/
  # mise/bin. Each /mnt/c entry is a 9P round trip per lookup, and `ollama serve`
  # execs nothing but its own runners, so none of it was ever needed.
  ollama-unit-path-is-store-only =
    pkgs.runCommand "ollama-unit-path-is-store-only" {
      inherit unitEnv;
      passAsFile = ["unitEnv"];
    } ''
      path_line=$(grep '^PATH=' "$unitEnvPath" || true)
      if [ -z "$path_line" ]; then
        echo 'GUARD: the ollama unit sets no explicit PATH.'
        echo '       An unset PATH is how the vendor unit inherited a 65-entry'
        echo '       interactive one in the first place. Set it explicitly.'
        exit 1
      fi
      bad=$(printf '%s\n' "''${path_line#PATH=}" | tr ':' '\n' \
        | grep -v '^/nix/store/' | grep -v '^$' || true)
      if [ -n "$bad" ]; then
        echo 'GUARD: the ollama unit PATH contains non-store entries:'
        printf '         %s\n' $bad
        echo '       The unit this replaced baked an interactive PATH with 29'
        echo '       dead entries. `ollama serve` execs nothing but its own'
        echo '       runners; this PATH must stay store-only.'
        exit 1
      fi
      touch $out
    '';

  # The driver library path is the one thing that must legitimately point
  # OUTSIDE the store, and it must be there or the GPU is silently unused.
  # Measured on this box with a per-request num_gpu:0 against the live server:
  # qwen2.5:7b runs at 83.4 tok/s on the GPU and 0.3 tok/s on the CPU. That
  # 278x is the difference between the SessionEnd capture completing and
  # blowing capture_local.py's 300s read timeout every single time.
  ollama-unit-exports-driver-libs =
    pkgs.runCommand "ollama-unit-exports-driver-libs" {
      inherit unitEnv;
      passAsFile = ["unitEnv"];
    } ''
      if ! grep -q '^LD_LIBRARY_PATH=..*' "$unitEnvPath"; then
        echo 'GUARD: the ollama unit does not export LD_LIBRARY_PATH.'
        echo '       The bundled CUDA runners reach the host libcuda.so.1 only'
        echo '       through it -- it is deliberately not in the store, because'
        echo '       the userspace driver must match the kernel one. Without'
        echo '       it every model silently falls back to the CPU.'
        exit 1
      fi
      touch $out
    '';

  # The recall hook must decide whether the embedder is alive BEFORE it spends
  # anything, and must say so when it is not.
  #
  # What this replaced: `kg recall ... 2>/dev/null | jq ... || true` followed by
  # `if [ -z "$digest" ]; then exit 0`. Three silencers on one line -- stderr
  # discarded, the exit code discarded twice over (by the pipeline, which
  # reports jq's status, and again by `|| true`), and an empty result treated as
  # success. Measured against an unreachable embedder: 123.5s of blocking, zero
  # bytes, exit 0 -- byte-identical to "nothing relevant found", and more than
  # the hook's entire 60s Claude Code budget.
  kg-recall-hook-probes-before-spending = pkgs.runCommand "kg-recall-hook-probes-before-spending" {} ''
    hook=${kgHook}/bin/kg-prompt-recall-hook

    # Grep the CODE, not the prose. Every check below runs against a
    # comment-stripped copy, because the first version of this guard did not
    # and was trivially satisfiable by a comment: deleting the real
    # `curl --connect-timeout ... --max-time ...` left the sentence
    # "# --connect-timeout AND --max-time: a black-holed address never
    # completes" behind, the grep matched it, and the guard passed on a hook
    # with an unbounded probe. Mutation-testing this guard is what found that;
    # a guard that reads its own documentation asserts nothing.
    grep -v '^[[:space:]]*#' "$hook" > code.sh || true

    fail() {
      echo "GUARD: $1"
      shift
      for line in "$@"; do echo "       $line"; done
      exit 1
    }

    # The anchor is `kg recall "` -- WITH the double quote -- and that detail
    # is load-bearing. A bare `kg recall` also matches this hook's own
    # diagnostic, printf 'claude-kg: recall FAILED (kg recall exited %s)...',
    # whose arguments contain `head -c 300 ... | tr`. Anchoring without the
    # quote made this guard fail on a CLEAN tree by "finding" that pipe, which
    # in turn made two of its mutation tests look detected when they were only
    # hitting the same false positive. Found by mutation-testing the guard
    # itself; do not loosen it back.
    #
    # The recall STATEMENT is that line plus the two before it: the call is
    # wrapped across lines by `timeout N \`, so a single-line grep would see
    # only half of it. `||` is squashed to _OR_ first so the shell's
    # or-operator is never mistaken for a pipe by check 4.
    stmt=$(grep -B2 'kg recall "' code.sh | tr '\n' ' ' | sed 's/||/ _OR_ /g' || true)

    # 1. A bounded probe must exist, and must run BEFORE any recall.
    probe_line=$(grep -n 'api/tags' code.sh | head -1 | cut -d: -f1 || true)
    recall_line=$(grep -n 'kg recall "' code.sh | head -1 | cut -d: -f1 || true)
    if [ -z "$probe_line" ]; then
      fail 'kg-prompt-recall-hook never probes the embedder.' \
        'Without a probe an absent backend costs 123s of silence per prompt.'
    fi
    if [ -z "$recall_line" ]; then
      fail 'kg-prompt-recall-hook no longer calls `kg recall`.'
    fi
    if [ "$probe_line" -ge "$recall_line" ]; then
      fail "the probe (line $probe_line) does not precede the recall (line $recall_line)." \
        'Probing after the expensive call defeats the entire purpose.'
    fi

    # 2. An unbounded probe is not a probe. A black-holed address never
    #    completes a handshake; an overloaded one connects and then stalls.
    #    Both ends must be capped.
    if ! grep -q -- '--connect-timeout' code.sh; then
      fail 'the embedder probe has no --connect-timeout.'
    fi
    if ! grep -q -- '--max-time' code.sh; then
      fail 'the embedder probe has no --max-time.'
    fi

    # 3. The recall itself must be bounded too, for the one case the probe
    #    cannot catch: a server that accepts the connection and then hangs.
    if ! printf '%s' "$stmt" | grep -q 'timeout [0-9]'; then
      fail '`kg recall` is not wrapped in a `timeout`.' \
        'The probe cannot catch a backend that answers and then stalls.'
    fi

    # 4. The exit code must come from `kg recall` itself, never from the tail
    #    of a pipeline. `kg recall ... | jq` reports JQ's success and throws
    #    the recall failure away; that exact defect is what made this hook
    #    unable to tell a dead backend from an empty graph.
    if printf '%s' "$stmt" | grep -q '|'; then
      fail '`kg recall` pipes into another command.' \
        'A pipeline reports the exit status of its LAST member, so the' \
        'recall failure is silently discarded. Capture to a variable with' \
        '`|| rc=$?` and parse it in a separate step.'
    fi

    # 5. ...and it must not be silenced by hand either.
    if printf '%s' "$stmt" | grep -q '2>/dev/null'; then
      fail 'the `kg recall` call sends stderr to /dev/null.' \
        'Its stderr is the only evidence of WHY a recall failed.'
    fi
    if printf '%s' "$stmt" | grep -qE '_OR_ +true'; then
      fail 'the `kg recall` call is swallowed by `|| true`.' \
        'That converts every backend failure into a successful empty result.'
    fi

    # 6. The unreachable branch has to tell somebody. On a UserPromptSubmit
    #    hook stdout is injected into the MODEL's context, not shown to the
    #    user; stderr plus a non-zero exit is what Claude Code surfaces.
    if ! grep -A3 'UNREACHABLE' code.sh | grep -q '>&2'; then
      fail 'the unreachable branch does not report on stderr.' \
        'stdout goes to the model, not to the user who needs to fix it.'
    fi

    # 7. ...but it must never BLOCK the prompt. Exit code 2 is Claude Code's
    #    "reject this prompt" signal for UserPromptSubmit. A missing embedder
    #    must degrade the turn, never cancel the user's work.
    if grep -qE '^[[:space:]]*exit 2[[:space:]]*$' code.sh; then
      fail 'the hook can exit 2, which BLOCKS the user prompt.' \
        'Use exit 1: non-blocking, and its stderr is still surfaced.'
    fi

    touch $out
  '';

  # The embedder must be loaded at boot and pinned there, not on a prompt.
  #
  # Measured in the 2026-11 ollama journal: 196 cold starts of the 274 MiB
  # embedder, "llama-server started in" p50 9.4s / max 164s, against a 45s
  # recall budget -- and when the hook gave up, Ollama aborted the load, so
  # the next prompt paid it again (30 of 69 embeds on 11-28 ended 499/400).
  # kg_server.py now asks for keep_alive -1 on every embed; this guard covers
  # the other half, the boot-time load that makes even the first prompt warm.
  #
  # BEHAVIOURAL, not a grep: it runs the very script the ollama-models unit
  # executes against a fake Ollama on the sandbox's loopback and inspects the
  # requests that arrive. A grep for "keep_alive" would pass on a comment, on
  # a string the script never sends, or on a loop over an empty list.
  ollama-models-pins-embedder-resident =
    pkgs.runCommand "ollama-models-pins-embedder-resident" {
      nativeBuildInputs = [pkgs.python3 pkgs.curl pkgs.coreutils];
      script = ollamaModelsUnit.Service.ExecStart;
      residentJson = builtins.toJSON residentModels;
    } ''
      fail() { echo "GUARD: $1"; shift; for l in "$@"; do echo "       $l"; done; exit 1; }

      if [ "$residentJson" = "[]" ]; then
        fail 'my.ollama.residentModels is empty: nothing pins the embedder.' \
          'Every prompt after an idle spell would pay a 10-160s cold load.'
      fi

      export HOME="$TMPDIR"
      cat > fake.py <<'PY'
      import http.server, json, sys
      log = open(sys.argv[1], "a")
      class H(http.server.BaseHTTPRequestHandler):
          def _send(self, code, body=b""):
              self.send_response(code)
              self.send_header("content-type", "application/json")
              self.send_header("content-length", str(len(body)))
              self.end_headers()
              if self.command != "HEAD":
                  self.wfile.write(body)
          def do_HEAD(self):
              self._send(200)
          def do_GET(self):
              self._send(200, b'{"version":"0.0.0"}')
          def do_POST(self):
              raw = self.rfile.read(int(self.headers.get("content-length") or 0))
              log.write(json.dumps({"path": self.path, "body": raw.decode()}) + "\n")
              log.flush()
              if self.path == "/api/pull":
                  self._send(200, b'{"status":"success"}\n')
              elif self.path == "/api/embed":
                  self._send(200, b'{"embeddings":[[0.1]]}')
              else:
                  self._send(404, b"{}")
          def log_message(self, *a):
              pass
      http.server.ThreadingHTTPServer(("127.0.0.1", 11434), H).serve_forever()
      PY
      # Closed descriptors: a background job holding the builder's stdout
      # would keep the build open after this script exits.
      python3 fake.py requests.log </dev/null >server.log 2>&1 &
      server=$!
      trap 'kill $server 2>/dev/null || true' EXIT
      up=0
      for _ in $(seq 1 50); do
        if curl -sf --max-time 1 http://127.0.0.1:11434/api/version >/dev/null 2>&1; then up=1; break; fi
        sleep 0.2
      done
      [ "$up" -eq 1 ] || fail 'the fake Ollama never came up.' "$(cat server.log)"

      rc=0
      OLLAMA_HOST=127.0.0.1:11434 timeout 120 "$script" >run.log 2>&1 || rc=$?
      if [ "$rc" -ne 0 ]; then
        fail "ollama-pull-models exited $rc against a healthy server:" "$(cat run.log)"
      fi

      python3 - "$residentJson" requests.log <<'PY'
      import json, sys
      want = json.loads(sys.argv[1])
      reqs = [json.loads(l) for l in open(sys.argv[2])]
      embeds = [json.loads(r["body"]) for r in reqs if r["path"] == "/api/embed"]
      bad = []
      for m in want:
          hits = [e for e in embeds if e.get("model") == m]
          if not hits:
              bad.append(f"{m}: never loaded (no /api/embed request for it)")
          elif not any(type(e.get("keep_alive")) is int and e["keep_alive"] == -1 for e in hits):
              bad.append(f"{m}: loaded with keep_alive={hits[-1].get('keep_alive')!r}, not -1;"
                         " Ollama will unload it and a prompt pays the reload")
      if bad:
          print("GUARD: ollama-models does not pin the resident models:")
          for b in bad:
              print("       " + b)
          sys.exit(1)
      print("ollama-models pins", want)
      PY
      touch $out
    '';
}
