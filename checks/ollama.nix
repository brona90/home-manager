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
# The same option makes `big-producer | grep -q X` FAIL ON A MATCH, at
# random: grep -q exits at the first hit, the producer takes SIGPIPE on its
# next write, and pipefail reports the 141. Only a producer that has already
# written everything into the 64 KiB pipe buffer escapes. Hand grep the
# files instead of piping them in. (This is how ollama-unit-pins-gpu-library
# turned master red at 7adf497 with the pinned path in its own "opened" list,
# on a tree byte-identical to the green PR head.)
#
# Inputs, passed by checks/default.nix. Nothing in this file reads flake.nix's
# scope; if it is not in this list, it is not available here.
#   pkgs       -- `pkgsFor system` for the system being checked.
#   ollamaUnit -- the rendered systemd user unit for the Ollama server, taken
#                 from the BUILT home configuration rather than from module
#                 source, so the guard sees what activation would write.
#   kgHook     -- the built kg-prompt-recall-hook package, likewise, so the
#                 guard reads the script that actually gets installed.
#   kgSessionHook -- the built kg-session-start-hook package, likewise.
#   kgPackage  -- the built claude-kg package, for kg-recall-service.
#   ollamaModelsUnit -- the rendered ollama-models oneshot, likewise; its
#                 ExecStart is the built ollama-pull-models script.
#   residentModels   -- my.ollama.residentModels from the same configuration.
#   cudaArch         -- my.ollama.cudaArch: the GPU's compute capability, "86".
#
# Paths are relative to THIS file, so anything at the repo root reads `../`.
{
  pkgs,
  ollamaUnit,
  kgHook,
  kgSessionHook,
  kgPackage,
  ollamaModelsUnit,
  residentModels,
  cudaArch,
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

  # The unit pins Ollama to ONE GPU library that the bundle really ships, and
  # warms that library up before `ollama serve` probes it.
  #
  # What this replaced: unpinned autodetection. Every start probed cuda_v13,
  # vulkan and cuda_v12 in turn, each under a ~30s watchdog, and answered
  # nothing until all of it finished (28-46s, measured with a second server on
  # its own port). The first CUDA process after boot is the slow one, so at
  # boot the probes routinely lost to that watchdog: of 12 starts in the
  # 2026-10/11 journal, 10 lost a CUDA probe and 4 lost both and served on the
  # CPU, once for 11 days. See my.ollama.gpuLibrary.
  #
  # Three ways to get this wrong, each of which this rejects:
  #   - a pin naming a directory the bundle does not ship (a bundle bump that
  #     renames cuda_v13): Ollama is then left with nothing but the CPU.
  #   - a pin without the warm-up: ONE probe, and it is the slow first one,
  #     which is worse at boot than probing two libraries.
  #   - a warm-up that loads a different library than the pin, that can fail
  #     the unit, or that systemd's default 90s start timeout can kill.
  #
  # The warm-up is RUN here, not grepped: the dynamic loader's own trace
  # (LD_DEBUG=files) must show the pinned libggml-cuda.so being opened. The
  # sandbox has no GPU, so this also exercises the no-device path, which must
  # still exit 0.
  #
  # MUTATION MATRIX, 2026-11-30. Each mutant replaced one anchor in a pristine
  # modules/ollama/default.nix, the guard(s) named were built alone and their
  # exit codes read, and the file was restored and its sha256 compared. Every
  # failure below is a GUARD: line, not a build error:
  #
  #   MUTANT                                         CAUGHT BY (exit)
  #   none (control)                                 nothing: both PASS (0)
  #   gpuLibrary default -> null                     this guard (1); the CPU case
  #                                                  of ollama-models-... (1)
  #   ExecStartPre warm-up removed                   this guard: no warm-up (1)
  #   warm-up warms cuda_v12, pin stays cuda_v13     this guard: never opened (1)
  #   warm-up exits 1 when it finds no GPU           this guard: exited 1 (1)
  #   TimeoutStartSec removed                        this guard: '' <= 90 (1)
  #   pin cuda_v14 (not in the bundle)               this guard: no such lib (1)
  #   warm-up without GGML_BACKEND_PATH              this guard: never opened (1)
  #   CPU test never fires (-eq 0 -> -lt 0)          ollama-models-...: exits 0 (1)
  #   CPU branch reports but leaves rc 0             ollama-models-...: exits 0 (1)
  #   CPU branch fails without saying why            ollama-models-...: no reason (1)
  #   bare name not normalised to :latest            ollama-models-...: healthy
  #                                                  server reported as failed (1)
  #
  # (Written while the pin was cuda_v13. The default is cuda_v12 since the
  # same day -- see ollama-gpu-library-has-native-sass, whose matrix re-ran
  # the warm-up row mirrored: warm-up cuda_v13, pin cuda_v12, caught (1).)
  #
  # The CPU check was also run for real, from a copy of the built script aimed
  # at a second `ollama serve` on its own port: GPU-loaded embedder exit 0;
  # the same server started without the driver path (CPU) exit 1, "running on
  # the CPU (size_vram 0)".
  ollama-unit-pins-gpu-library =
    pkgs.runCommand "ollama-unit-pins-gpu-library" {
      inherit unitEnv;
      passAsFile = ["unitEnv"];
      execStart = ollamaUnit.Service.ExecStart;
      warmup = ollamaUnit.Service.ExecStartPre or "";
      startTimeout = toString (ollamaUnit.Service.TimeoutStartSec or "");
    } ''
      fail() { echo "GUARD: $1"; shift; for l in "$@"; do echo "       $l"; done; exit 1; }

      gpu_lib=$(sed -n 's/^OLLAMA_LLM_LIBRARY=//p' "$unitEnvPath")
      if [ -z "$gpu_lib" ]; then
        fail 'the ollama unit does not pin OLLAMA_LLM_LIBRARY.' \
          'Unpinned, every start probes three libraries (28-46s), and at boot' \
          'both CUDA probes lost to the watchdog at 4 of 12 starts: CPU-only.'
      fi
      server_bin=''${execStart%% *}
      lib_dir=$(dirname "$(dirname "$server_bin")")/lib/ollama
      if [ ! -f "$lib_dir/$gpu_lib/libggml-cuda.so" ]; then
        fail "OLLAMA_LLM_LIBRARY=$gpu_lib, but the bundle has no $gpu_lib/libggml-cuda.so." \
          "It ships: $(cd "$lib_dir" && ls -d */ | tr '\n' ' ')" \
          'A pin the bundle does not ship leaves Ollama only the CPU runners.'
      fi

      if [ -z "$warmup" ]; then
        fail 'the ollama unit pins a GPU library but has no ExecStartPre warm-up.' \
          'With one library there is one probe, and the first CUDA process after' \
          'boot is the one that loses to the ~30s watchdog.'
      fi
      if ! [ "$startTimeout" -gt 90 ] 2>/dev/null; then
        fail "TimeoutStartSec is '$startTimeout'; it must exceed systemd's 90s default," \
          'which covers ExecStartPre: a slow boot-time warm-up would get the unit killed.'
      fi

      export HOME="$TMPDIR"
      rc=0
      LD_DEBUG=files LD_DEBUG_OUTPUT="$TMPDIR/ld" timeout 300 "''${warmup#-}" >warm.log 2>&1 || rc=$?
      if [ "$rc" -ne 0 ]; then
        fail "the warm-up exited $rc with no GPU present; it must always exit 0." \
          'A warm-up that fails takes the server down with it.' "$(cat warm.log)"
      fi
      # grep reads the trace files itself: `cat ld.* | grep -q` under pipefail
      # failed whenever cat was still writing at the match (~68 KiB of trace,
      # 314 of 500 replays). No trace files at all leaves the glob literal, and
      # grep exits 2 on it: still a failure, never a pass.
      if ! grep -qsF -- "file=$lib_dir/$gpu_lib/libggml-cuda.so " "$TMPDIR"/ld.*; then
        fail "the warm-up never opened $lib_dir/$gpu_lib/libggml-cuda.so." \
          'Warming a different library than the pinned one warms nothing Ollama uses.' \
          "Libraries it opened: $(cat "$TMPDIR"/ld.* 2>/dev/null | grep -oE 'file=[^ ]*libggml-[a-z]+\.so' | sort -u | tr '\n' ' ')"
      fi
      echo "ollama pinned to $gpu_lib, warmed by $(basename "''${warmup#-}") (start timeout ''${startTimeout}s)"
      touch $out
    '';

  # The pinned GPU library must carry NATIVE code (SASS) for this GPU, not
  # just PTX the driver has to JIT-compile on the request path.
  #
  # What this replaced: a pin to cuda_v13, which in Ollama 0.33.2 is PTX-only
  # -- no SASS for any architecture -- while cuda_v12 has sm_86 SASS. Every
  # kernel then compiles in the driver the first time a process launches it,
  # and an embedder launches a different set per input length. Live, on the
  # day the pin shipped: embeds of 0.15-0.2s with one in five at ~4s, and the
  # 6s recall hook timing out on 3 of 6 prompts.
  #
  # MEASURED 2026-11-30, RTX 3090 (sm_86), driver 621.40 / CUDA 13.5: a second
  # `ollama serve` on :11999 (cwd $HOME, as the unit), the GPU warmed first,
  # nomic-embed-text loaded, then the same 30 /api/embed calls of 1-1421
  # tokens. "new JIT files" counts files that appeared in CUDA_CACHE_PATH
  # during the 30 -- the driver's JIT output.
  #
  #   run                                     load    p50   max    >1s  new JIT files
  #   cuda_v13, empty JIT cache               76.4s   294ms 34.1s  10   11 (on 9 of the slow 10)
  #     same process, second pass                -    150ms  0.27s  0    0
  #   cuda_v13, that cache, new process        9.9s   193ms  1.7s   2    0
  #   cuda_v13, copy of live ~/.nv cache       9.9s   234ms  6.5s   5    3 (5.1-6.5s each)
  #   cuda_v13, same + CUDA_CACHE_MAXSIZE 4G  10.8s   270ms  6.2s   6    3
  #   cuda_v12, empty JIT cache               11.8s   216ms  2.6s   3    0
  #   cuda_v12, CUDA_CACHE_DISABLE=1          10.3s   195ms  1.6s   3    0
  #   cuda_v12 + 15- and 1800-token warm-up   11.3s   176ms  0.47s  0    0
  #
  # So: cuda_v13's slow embeds are JIT (they coincide with new cache files;
  # cuda_v12 never writes the cache and is unaffected by disabling it), the
  # cache was not evicting (4 GiB changed nothing; it had simply never seen
  # those kernels), and cuda_v12's own 1.1-2.6s first-use costs are not JIT
  # and are what my.ollama.warmupInputWords pays at boot -- which is why
  # ollama-models-pins-embedder-resident now requires those warm-ups.
  #
  # The guard READS THE BINARY: checks/cuda-fatbin-archs.py walks the
  # .nv_fatbin containers of the pinned libggml-cuda.so (its parse was
  # cross-checked against NVIDIA's cuobjdump; see that file). A pin by name
  # proves nothing -- a bundle bump can change what a directory is built for
  # without renaming it, which is exactly how cuda_v13 looked like the obvious
  # choice. A parse that finds no fatbin at all fails too, rather than
  # reading as "no SASS" or as a pass.
  #
  # MUTATION MATRIX, 2026-11-30. Each mutant replaced one anchor in a pristine
  # modules/ollama/default.nix (or, for the parse row, this file), the named
  # guards were built alone and their exit codes read, and both files were
  # restored and their sha256 compared after every case. Every failure is a
  # GUARD: line, none a build error:
  #
  #   MUTANT                                        CAUGHT BY (exit)
  #   none (control)                                nothing: this guard, -models-
  #                                                 and -pins-gpu-library PASS (0)
  #   gpuLibrary default back to cuda_v13           this guard: no sm_86 SASS (1);
  #                                                 ollama-unit-pins-gpu-library
  #                                                 PASSES it (0) -- as it did #67
  #   cudaArch 86 -> 87                             this guard: no sm_87 SASS (1)
  #   guard reads a .so with no fatbin              this guard: parser exit 2 (1)
  #   warm-up warms cuda_v13, pin cuda_v12          -pins-gpu-library: never
  #                                                 opened (1)
  #   warmupInputWords [13 1800] -> [1800]          -models-: no short warm-up (1)
  #   warmupInputWords [13 1800] -> [13]            -models-: no long warm-up (1)
  #   warmupInputWords -> []                        -models-: neither (1)
  #   warm-up input ignores its length              -models-: neither (1)
  #   warm-up skipped (`continue` before it)        -models-: neither (1)
  #
  # The two one-length rows first failed as BUILD errors, not detections: the
  # warm-up loop iterated a bare word list, and a one-element one is SC2043,
  # which writeShellApplication's shellcheck turns into a build failure. A
  # real bug -- `warmupInputWords = [1800]` would have broken `hms` -- fixed
  # with an array, after which both rows fail with the GUARD: line above.
  #
  # To re-run one: mutate the anchor, then
  #   nix build .#checks.x86_64-linux.ollama-gpu-library-has-native-sass --no-link; echo $?
  ollama-gpu-library-has-native-sass =
    pkgs.runCommand "ollama-gpu-library-has-native-sass" {
      nativeBuildInputs = [pkgs.python3];
      inherit unitEnv cudaArch;
      passAsFile = ["unitEnv"];
      execStart = ollamaUnit.Service.ExecStart;
    } ''
      fail() { echo "GUARD: $1"; shift; for l in "$@"; do echo "       $l"; done; exit 1; }

      gpu_lib=$(sed -n 's/^OLLAMA_LLM_LIBRARY=//p' "$unitEnvPath")
      if [ -z "$gpu_lib" ]; then
        fail 'the ollama unit pins no OLLAMA_LLM_LIBRARY, so nothing says which CUDA build runs.' \
          'See ollama-unit-pins-gpu-library for why it must be pinned.'
      fi
      server_bin=''${execStart%% *}
      cuda_so=$(dirname "$(dirname "$server_bin")")/lib/ollama/$gpu_lib/libggml-cuda.so
      if [ ! -f "$cuda_so" ]; then
        fail "OLLAMA_LLM_LIBRARY=$gpu_lib, but there is no $cuda_so."
      fi

      rc=0
      python3 ${./cuda-fatbin-archs.py} "$cuda_so" >archs.txt || rc=$?
      if [ "$rc" -ne 0 ]; then
        fail "could not read the GPU code in $gpu_lib/libggml-cuda.so (parser exit $rc):" \
          "$(cat archs.txt)" \
          'A library with no fatbin is no CUDA build at all; never treat that as a pass.'
      fi
      sass=$(sed -n 's/^sass *//p' archs.txt)
      ptx=$(sed -n 's/^ptx *//p' archs.txt)
      case " $sass " in
        *" $cudaArch "*) ;;
        *)
          fail "OLLAMA_LLM_LIBRARY=$gpu_lib has no SASS for sm_$cudaArch (my.ollama.cudaArch)." \
            "SASS: ''${sass:-none}   PTX: ''${ptx:-none}" \
            'Without native code the driver JIT-compiles every kernel from PTX the first time' \
            'a process launches it -- seconds per new input shape, on the request path. Pin the' \
            'library that has SASS for this GPU (cuda_v12 for sm_86), or correct cudaArch.'
          ;;
      esac
      echo "ollama $gpu_lib has sm_$cudaArch SASS ($(sed -n 's/^containers //p' archs.txt) fatbin containers)"
      touch $out
    '';

  # The read-side hooks must bound every backend call, keep the exit code of
  # the recall, and say why when it fails.
  #
  # What this replaced: `kg recall ... 2>/dev/null | jq ... || true` followed by
  # `if [ -z "$digest" ]; then exit 0`. Three silencers on one line -- stderr
  # discarded, the exit code discarded twice over (by the pipeline, which
  # reports jq's status, and again by `|| true`), and an empty result treated as
  # success. Measured against an unreachable embedder: 123.5s of blocking, zero
  # bytes, exit 0 -- byte-identical to "nothing relevant found", and more than
  # the hook's entire 60s Claude Code budget.
  #
  # SINCE 2026-12-01 the PROMPT hook no longer probes /api/tags: the probe was
  # a round trip on every prompt to learn what the recall's own error already
  # says (kg_server's 5s connect bound, and kg_hook._classify naming the
  # backend). So the "probe precedes the recall" rule below now reads the
  # SESSION-START hook, which still probes, and the prompt hook is held to the
  # rest -- a bounded service call, a bounded and unsilenced fallback, never
  # exit 2 -- here, and to "an unreachable embedder is reported, fast, as one
  # strike" by case H of kg-read-hooks-stay-in-budget, which RUNS it against a
  # refused port instead of grepping for a branch.
  kg-recall-hook-probes-before-spending = pkgs.runCommand "kg-recall-hook-probes-before-spending" {} ''
    prompt_hook=${kgHook}/bin/kg-prompt-recall-hook
    session_hook=${kgSessionHook}/bin/kg-session-start-hook

    # Grep the CODE, not the prose. Every check below runs against a
    # comment-stripped copy, because the first version of this guard did not
    # and was trivially satisfiable by a comment: deleting the real
    # `curl --connect-timeout ... --max-time ...` left the sentence
    # "# --connect-timeout AND --max-time: a black-holed address never
    # completes" behind, the grep matched it, and the guard passed on a hook
    # with an unbounded probe. Mutation-testing this guard is what found that;
    # a guard that reads its own documentation asserts nothing.
    grep -v '^[[:space:]]*#' "$prompt_hook" > prompt.sh || true
    grep -v '^[[:space:]]*#' "$session_hook" > session.sh || true

    fail() {
      echo "GUARD: $1"
      shift
      for line in "$@"; do echo "       $line"; done
      exit 1
    }

    # The anchors carry their opening double quote -- `kg recall "` and
    # `kg prompt-hook "` -- and that detail is load-bearing. A bare `kg recall`
    # also matched the old hook's own diagnostic, printf 'claude-kg: recall
    # FAILED (kg recall exited %s)...', whose arguments contain `head -c 300
    # ... | tr`. Anchoring without the quote made this guard fail on a CLEAN
    # tree by "finding" that pipe. Found by mutation-testing the guard itself;
    # do not loosen it back.
    #
    # A STATEMENT is the anchored line plus the lines around it: each call is
    # wrapped (`timeout N \`, the call, `|| rc=$?`), so a single-line grep sees
    # only part of it. `||` is squashed to _OR_ first so the shell's
    # or-operator is never mistaken for a pipe.
    statement() { { grep -B2 -A1 "$1" "$2" || true; } | tr '\n' ' ' | sed 's/||/ _OR_ /g'; }

    # held FILE ANCHOR NAME: the call is bounded, its exit code is its own,
    # and nothing silences it.
    held() {
      local stmt
      if ! grep -q "$2" "$1"; then
        fail "$3 is gone from $1."
      fi
      stmt=$(statement "$2" "$1")
      if ! printf '%s' "$stmt" | grep -qE 'timeout (-k [0-9]+ )?("?\$|[0-9])'; then
        fail "$3 in $1 is not wrapped in a timeout." \
          'Nothing else catches a backend that accepts the connection and then stalls.'
      fi
      # A pipeline reports the status of its LAST member; `kg recall | jq`
      # reported jq's success and threw the recall failure away.
      if printf '%s' "$stmt" | grep -q '|'; then
        fail "$3 in $1 pipes into another command." \
          'Capture with `|| rc=$?` and parse in a separate step.'
      fi
      if printf '%s' "$stmt" | grep -q '2>/dev/null'; then
        fail "$3 in $1 sends stderr to /dev/null." \
          'Its stderr is the only evidence of WHY a recall failed.'
      fi
      if printf '%s' "$stmt" | grep -qE '_OR_ +true'; then
        fail "$3 in $1 is swallowed by || true." \
          'That converts every backend failure into a successful empty result.'
      fi
    }

    # 1. Session start: a bounded probe, BEFORE its recall.
    probe_line=$(grep -n 'api/tags' session.sh | head -1 | cut -d: -f1 || true)
    recall_line=$(grep -n 'kg recall "' session.sh | head -1 | cut -d: -f1 || true)
    if [ -z "$probe_line" ]; then
      fail 'kg-session-start-hook never probes the embedder.' \
        'Without a probe an absent backend costs 123s of silence per session.'
    fi
    if [ -z "$recall_line" ] || [ "$probe_line" -ge "$recall_line" ]; then
      fail "the session-start probe (line $probe_line) does not precede its recall (line ''${recall_line:-none})."
    fi
    probe=$({ grep -B1 -A1 'api/tags' session.sh || true; } | tr '\n' ' ')
    if ! printf '%s' "$probe" | grep -q -- '--connect-timeout' \
      || ! printf '%s' "$probe" | grep -q -- '--max-time'; then
      fail 'the session-start embedder probe is not bounded by both --connect-timeout and --max-time.' \
        'A black-holed address never completes the handshake; an overloaded one stalls after it.'
    fi
    held session.sh 'kg recall "' 'the session-start kg recall'

    # 2. Prompt: the service call is bounded at both ends. It runs on every
    #    prompt, so an unbounded one is the 45s stall again.
    svc=$({ grep -B4 -A1 '"$recall_url"' prompt.sh || true; } | tr '\n' ' ')
    if ! printf '%s' "$svc" | grep -q 'curl'; then
      fail 'kg-prompt-recall-hook no longer asks kg-recall-service with curl.'
    fi
    if ! printf '%s' "$svc" | grep -q -- '--connect-timeout' \
      || ! printf '%s' "$svc" | grep -q -- '--max-time'; then
      fail 'the prompt hook calls kg-recall-service without both --connect-timeout and --max-time.' \
        'Inside WSL a connection to an unbound port hangs until the connect timeout.'
    fi

    # 3. Prompt: the fallback recall is bounded and unsilenced.
    held prompt.sh 'kg prompt-hook "' 'the prompt fallback kg prompt-hook'

    # 4. Neither path may BLOCK the prompt. Exit code 2 is Claude Code's
    #    "reject this prompt" signal for UserPromptSubmit; a missing embedder
    #    must degrade the turn, never cancel the user's work. The fallback's
    #    own code is passed through only for 0 and 1.
    if grep -qE '^[[:space:]]*exit 2[[:space:]]*$' prompt.sh; then
      fail 'the prompt hook can exit 2, which BLOCKS the user prompt.' \
        'Use exit 1: non-blocking, and its stderr is still surfaced.'
    fi
    if grep -q 'exit "$recall_rc"' prompt.sh \
      && ! grep -qE '^[[:space:]]*0 \| 1\) exit "\$recall_rc"' prompt.sh; then
      fail "the prompt hook passes the fallback's exit code through unfiltered;" \
        'only 0 and 1 may reach Claude Code (2 would block the prompt).'
    fi

    touch $out
  '';

  # Both read-side hooks stay inside a few seconds against a backend that is
  # up and never answers -- and cost ~nothing once one has failed.
  #
  # The guard above reads the script. This one RUNS it, because the failure it
  # exists for was invisible to reading: every step was bounded, the probe
  # passed, the recall had a `timeout', and still nearly every prompt for two
  # weeks blocked for 45s and injected nothing, because the bounds were big and
  # they added up. A grep for `timeout' passes on `timeout 45'. Only a clock
  # can tell 6s from 45s.
  #
  # Each case runs the INSTALLED hook (the package activation puts in the
  # profile) with OLLAMA_URL and QDRANT_URL pointed at
  # kg-stalling-backend.py, which answers the liveness questions and stalls on
  # everything else -- the "embedder answering" timeout, exactly. The real
  # `kg' CLI runs against it: nothing in the hook is stubbed.
  #
  # The ceilings are this guard's own numbers, NOT the module's options, on
  # purpose. Read from the options, raising promptBudget back to 45 would move
  # the bar with it and pass. They are the promise: a per-prompt cost of a
  # few seconds (promptBudget 6 + 1s kill grace + 2s of slack), a session
  # start a little more, and a tripped breaker under a second and a half. The
  # slack is not generosity: with the load average at 29 a TERMed Python took
  # 2s to die and the hook came in at 7.0s, so a ceiling of budget + 1 would
  # fail on a busy machine for reasons this guard does not care about. 9s
  # against a 45s regression leaves no room for doubt either way.
  #
  # The timing cases also require the hook to report that its deadline cut
  # `kg recall' off, so a hook that simply skipped the recall cannot pass them
  # vacuously; the skip cases (breaker open, resume, fork) read the backend's
  # request log, so a hook that "skipped" while still sending requests cannot
  # pass them either.
  #
  # MUTATION MATRIX, 2026-11-30. Each mutant replaced one anchor in a pristine
  # copy of modules/claude-kg/default.nix, this guard was built alone and its
  # exit code read, and the file was restored and its sha256 compared before
  # the next case. Twelve cases, all correct:
  #
  #   MUTANT                                          CAUGHT BY
  #   none (control)                                  nothing: PASSES   (0)
  #   promptBudget default 6 -> 45                    A: took 45.1s     (1)
  #   prompt recall back to a fixed 45s ceiling       A: took 45.2s     (1)
  #   cap_secs yields 0 (= NO limit, timeout & curl)  A: took 124.9s    (1)
  #   breaker stamp never written                     A: 0 strikes      (1)
  #   one timeout counts as a hard failure            A: 2 strikes      (1)
  #   prompt hook ignores an open breaker             B: took 6.2s      (1)
  #   breaker notice exits 2 (blocks the prompt)      B: exit 2         (1)
  #   resume/fork treated like startup                C: took 8.2s      (1)
  #   session-start recall back to a fixed 30s        D: took 31.1s     (1)
  #   expired breaker still honoured                  F: no retry       (1)
  #   missing model counted as one strike             G: not tripped    (1)
  #
  # Three mutants first had to be REWRITTEN to be well-formed: `if false',
  # dropping the `timeout' wrapper, and a literal `timeout 30' each left a
  # variable unused or code unreachable, so shellcheck failed the hook's own
  # build and the guard "failed" without ever running. That is a build error,
  # not a detection, and was not counted. The two 45s rows are the pair that
  # matters most: kg-recall-hook-probes-before-spending above PASSES the
  # fixed-45s mutant, because a `timeout' wrapper is present -- which is
  # exactly how the 45s stall shipped. Only this guard's clock refuses it.
  #
  # SECOND MATRIX, 2026-12-01, when the prompt recall moved into kg_hook.py
  # behind kg-recall-service and the prompt hook lost its probe (cases H, I
  # and S were added for it). Same method: one anchor per mutant in a pristine
  # copy, the named check built alone, exit code read, file restored and its
  # sha256 compared (all matched). Control: this guard and
  # kg-recall-hook-probes-before-spending PASS (0).
  #
  #   MUTANT                                          CAUGHT BY
  #   unreachable embedder = 2 strikes (kg_hook)      package unit test (1)
  #   activating ollama ignored (kg_hook)             I: no notice      (1)
  #   session-start unreachable back to 2 strikes     H: 2 strikes      (1)
  #   session-start ignores activating                I: no notice      (1)
  #   service ignores its 4s budget (60s)             S1: HTTP 000      (1)
  #   recall depth back to 1                          package unit test (1)
  #   prompt truncation removed                       package unit test (1)
  #   service curl loses --max-time                   probes-before-spending (1)
  #   fallback not wrapped in timeout                 probes-before-spending (1)
  #   fallback exit code passed through incl. 2       probes-before-spending (1)
  #
  # The three "package unit test" rows fail this guard's BUILD -- the hook
  # depends on the package, whose installCheck runs tests/test_prompt_hook.py
  # -- which is a detection by a test written for exactly that rule, not a
  # malformed mutant: each one is a one-token change that builds when the
  # test is removed.
  #
  # To re-run one: mutate the anchor, then
  #   nix build .#checks.x86_64-linux.kg-read-hooks-stay-in-budget --no-link; echo $?
  # and read the exit code; put the file back and compare its digest.
  kg-read-hooks-stay-in-budget =
    pkgs.runCommand "kg-read-hooks-stay-in-budget" {
      nativeBuildInputs = [pkgs.python3 pkgs.git pkgs.coreutils pkgs.gnugrep pkgs.curl];
    } ''
      prompt_hook=${kgHook}/bin/kg-prompt-recall-hook
      session_hook=${kgSessionHook}/bin/kg-session-start-hook

      PROMPT_CEILING_MS=9000
      SESSION_CEILING_MS=11000
      SKIP_CEILING_MS=1500

      fail() {
        echo "GUARD: $1"
        shift
        for line in "$@"; do echo "       $line"; done
        echo '       --- hook stdout ---'; cat "$hook_out" 2>/dev/null || true
        echo '       --- hook stderr ---'; cat "$hook_err" 2>/dev/null || true
        echo '       --- backend requests ---'; cat "$req_log" 2>/dev/null || true
        exit 1
      }

      export HOME="$TMPDIR/home"
      mkdir -p "$HOME"
      unset XDG_CACHE_HOME
      # kg_server builds its httpx client at import, and stdenv's
      # SSL_CERT_FILE names a file that does not exist; see package.nix.
      unset SSL_CERT_FILE NIX_SSL_CERT_FILE
      breaker="$HOME/.cache/claude-kg/read-hook-breaker"
      # Absolute, because the builder cds into a repository below and the
      # fake backend keeps the cwd it was started in. NOT named out/err/log:
      # $out is this derivation's own output path.
      req_log="$TMPDIR/requests.log"
      hook_out="$TMPDIR/hook.out"
      hook_err="$TMPDIR/hook.err"

      : > "$req_log"
      python3 ${./kg-stalling-backend.py} "$TMPDIR/port" "$req_log" &
      srv=$!
      trap 'kill "$srv" 2>/dev/null || true' EXIT
      for _ in $(seq 1 100); do
        [ -s "$TMPDIR/port" ] && break
        sleep 0.1
      done
      [ -s "$TMPDIR/port" ] || fail 'the fake backend never bound a port.'
      port=$(cat "$TMPDIR/port")
      export OLLAMA_URL="http://127.0.0.1:$port"
      export QDRANT_URL="http://127.0.0.1:$port"
      # The cases up to I run the shell hook's own fallback path; the
      # resident service gets its own cases (S) further down.
      export KG_RECALL_URL=""
      # A port nothing listens on: bound, then released.
      free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'; }
      closed_port=$(free_port)

      # A repository, so the session-start hook has a seed and runs recall.
      git init -q "$TMPDIR/repo"
      cd "$TMPDIR/repo"

      # run HOOK JSON -> rc, ms; stdout/stderr in hook_out/hook_err; requests in req_log.
      run() {
        : > "$req_log"
        rm -f "$hook_out" "$hook_err"
        local s e
        s=$(date +%s%3N)
        rc=0
        printf '%s' "$2" | "$1" > "$hook_out" 2> "$hook_err" || rc=$?
        e=$(date +%s%3N)
        ms=$((e - s))
        echo "  $(basename "$1") $2 -> rc=$rc in ''${ms}ms"
      }
      asked() { grep -c . "$req_log" || true; }
      # Proof the recall itself was started and then cut off by the deadline,
      # rather than skipped (which would make any timing vacuous). Read from
      # the hook's own report, NOT from the request log: on a loaded machine
      # (load average 29 while this was written) the recall's Python import
      # alone can outlast the budget, so "kg reached the backend" is a fact
      # about the machine, while "the hook's deadline cut kg recall off" is
      # the property under test.
      cut_off() { grep -q 'did not finish inside the' "$1"; }

      prompt='{"prompt":"how do the knowledge graph read hooks behave"}'

      # The strike count in the stamp, or 0 with no stamp.
      strikes() {
        local e k r
        e=""
        k=0
        [ -r "$breaker" ] || { echo 0; return; }
        { read -r e k r || true; } < "$breaker"
        echo "''${k:-0}"
      }

      # A. Prompt, backend stalls after the probe. Bounded, non-blocking,
      #    reported, the recall really was attempted, and ONE strike recorded.
      rm -f "$breaker"
      run "$prompt_hook" "$prompt"
      [ "$rc" -eq 1 ] || fail "A: prompt hook exited $rc on a stalled recall; want 1 (non-blocking, reported)." \
        'exit 0 hides the failure; exit 2 BLOCKS the user prompt.'
      [ "$ms" -le "$PROMPT_CEILING_MS" ] || fail "A: prompt hook took ''${ms}ms against a stalled backend (ceiling ''${PROMPT_CEILING_MS}ms)." \
        'This is the 45s-per-prompt failure. The hook must give up within its budget.'
      cut_off "$hook_err" || fail 'A: the prompt hook did not report on stderr that the budget cut its recall off,' \
        'so either it never attempted the recall (and its timing proves nothing) or it hid why.'
      [ "$(strikes)" -eq 1 ] || fail "A: one recall timeout left $(strikes) strike(s) in the breaker; want exactly 1."

      # A2. One timeout is jitter, not an outage: the next prompt must try
      #     again (still bounded), and its timeout is what trips the breaker.
      #     This is the allow direction -- a breaker that opened on any
      #     failure would pass B below and fail here.
      run "$prompt_hook" "$prompt"
      if [ "$(asked)" -eq 0 ] || ! cut_off "$hook_err"; then
        fail 'A2: a single slow recall opened the breaker; it must take two.' \
          'Measured live, the same recall took 3.6s then 6.4s a minute apart.'
      fi
      [ "$ms" -le "$PROMPT_CEILING_MS" ] || fail "A2: prompt hook took ''${ms}ms (ceiling ''${PROMPT_CEILING_MS}ms)."
      [ "$(strikes)" -ge 2 ] || fail 'A2: a second consecutive timeout did not trip the breaker.' \
        'Without it the same budget is spent again on every following prompt.'

      # B. Prompt again, breaker open. ~0s, says so, asks the backend nothing.
      run "$prompt_hook" "$prompt"
      [ "$rc" -eq 1 ] || fail "B: prompt hook exited $rc with the breaker open; want 1 (non-blocking, reported)."
      [ "$ms" -le "$SKIP_CEILING_MS" ] || fail "B: prompt hook took ''${ms}ms with the breaker open (ceiling ''${SKIP_CEILING_MS}ms)."
      [ "$(asked)" -eq 0 ] || fail 'B: prompt hook contacted the backend while the breaker was open.'
      [ "$(grep -c . "$hook_err" || true)" -eq 1 ] || fail 'B: the breaker notice must be exactly one line on stderr.'

      # C. Resume and fork: primer + probe only. No counts, no recall.
      for src in resume fork; do
        rm -f "$breaker"
        run "$session_hook" "{\"source\":\"$src\"}"
        [ "$rc" -eq 0 ] || fail "C: session-start ($src) exited $rc; SessionStart must exit 0 or its stdout is discarded."
        grep -q 'is ACTIVE' "$hook_out" || fail "C: session-start ($src) did not print the primer."
        [ "$ms" -le "$SKIP_CEILING_MS" ] || fail "C: session-start ($src) took ''${ms}ms (ceiling ''${SKIP_CEILING_MS}ms)."
        [ "$(grep -vc ' /api/tags$' "$req_log" || true)" -eq 0 ] || fail "C: session-start ($src) did more than probe the embedder." \
          'The resumed transcript already carries the stats and digest.'
      done

      # D. Startup, recall stalls. Bounded, primer and counts injected,
      #    exit 0, and a strike recorded.
      rm -f "$breaker"
      run "$session_hook" '{"source":"startup"}'
      [ "$rc" -eq 0 ] || fail "D: session-start exited $rc; SessionStart must exit 0 or its stdout is discarded."
      [ "$ms" -le "$SESSION_CEILING_MS" ] || fail "D: session-start took ''${ms}ms against a stalled recall (ceiling ''${SESSION_CEILING_MS}ms)." \
        '10 of 34 Windows session starts were cancelled at 45s, losing the primer.'
      grep -q 'is ACTIVE' "$hook_out" || fail 'D: session-start did not print the primer.'
      grep -q 'Graph: 3 entities, 3 relations' "$hook_out" || fail 'D: session-start did not report the point counts.'
      cut_off "$hook_out" || fail 'D: session-start did not report that the budget cut its recall off,' \
        'so either it never attempted the recall (and its timing proves nothing) or it hid why.'
      [ "$(strikes)" -ge 1 ] || fail 'D: a failed session-start recall left no strike in the breaker.'

      # E. Startup with the breaker open: primer, notice, no backend.
      printf '%s 2 test failure\n' "$(date +%s)" > "$breaker"
      run "$session_hook" '{"source":"startup"}'
      [ "$rc" -eq 0 ] || fail "E: session-start exited $rc with the breaker open; want 0."
      [ "$ms" -le "$SKIP_CEILING_MS" ] || fail "E: session-start took ''${ms}ms with the breaker open (ceiling ''${SKIP_CEILING_MS}ms)."
      grep -q 'is ACTIVE' "$hook_out" || fail 'E: session-start dropped the primer with the breaker open.'
      [ "$(asked)" -eq 0 ] || fail 'E: session-start contacted the backend while the breaker was open.'

      # F. A breaker older than the cooldown is ignored: the hook tries again.
      printf '%s 2 old failure\n' "$(( $(date +%s) - 100000 ))" > "$breaker"
      run "$prompt_hook" "$prompt"
      [ "$(asked)" -ge 1 ] || fail 'F: an expired breaker still suppressed the backend; it must retry after the cooldown.'

      # G. A HARD failure (here: the embedder lacks the model) trips the
      #    breaker at once -- nothing about the next prompt will differ -- so
      #    the very next run asks the backend nothing.
      rm -f "$breaker"
      EMBED_MODEL=no-such-model run "$prompt_hook" "$prompt"
      [ "$rc" -eq 1 ] || fail "G: prompt hook exited $rc on a missing model; want 1."
      [ "$(strikes)" -ge 2 ] || fail 'G: a hard failure did not trip the breaker at once.'
      EMBED_MODEL=no-such-model run "$prompt_hook" "$prompt"
      [ "$(asked)" -eq 0 ] || fail 'G: after a hard failure the next prompt still contacted the backend.'

      # H. The embedder does not answer at all (refused here; under WSL2 the
      #    same thing hangs to kg_server's 5s connect bound). The prompt hook
      #    has no probe since 2026-12-01, so this is what proves it still
      #    reports it, inside the budget, on stderr -- and as ONE strike:
      #    after a WSL boot that is Ollama not having bound its port yet.
      rm -f "$breaker"
      OLLAMA_URL="http://127.0.0.1:$closed_port" run "$prompt_hook" "$prompt"
      [ "$rc" -eq 1 ] || fail "H: prompt hook exited $rc with the embedder refusing; want 1."
      [ "$ms" -le "$PROMPT_CEILING_MS" ] || fail "H: prompt hook took ''${ms}ms with the embedder refusing (ceiling ''${PROMPT_CEILING_MS}ms)."
      grep -q 'embedder UNREACHABLE' "$hook_err" || fail 'H: an unreachable embedder was not reported as such on stderr.'
      [ "$(strikes)" -eq 1 ] || fail "H: an unreachable embedder left $(strikes) strike(s); want exactly 1." \
        'Two paused recall for the whole cooldown after every WSL boot.'
      # ...and the session-start probe agrees.
      rm -f "$breaker"
      OLLAMA_URL="http://127.0.0.1:$closed_port" run "$session_hook" '{"source":"resume"}'
      grep -q 'NOT REACHABLE' "$hook_out" || fail 'H: session-start did not report the unreachable embedder.'
      [ "$(strikes)" -eq 1 ] || fail "H: session-start counted an unreachable embedder as $(strikes) strike(s); want 1."

      # I. The ollama unit is still `activating': no strike at all, a notice,
      #    and the prompt hook does not even ask the backend. systemctl is a
      #    stand-in on PATH; on the machine it is the host's /usr/bin one.
      mkdir -p "$TMPDIR/stub"
      printf '#!/bin/sh\necho activating\n' > "$TMPDIR/stub/systemctl"
      chmod +x "$TMPDIR/stub/systemctl"
      rm -f "$breaker"
      PATH="$TMPDIR/stub:$PATH" run "$prompt_hook" "$prompt"
      [ "$rc" -eq 1 ] || fail "I: prompt hook exited $rc with ollama activating; want 1 (reported, non-blocking)."
      grep -q 'still starting' "$hook_err" || fail 'I: prompt hook did not say the embedder is still starting.'
      [ "$(strikes)" -eq 0 ] || fail "I: an activating embedder left $(strikes) strike(s); want 0."
      [ "$(asked)" -eq 0 ] || fail 'I: prompt hook asked the backend while ollama was activating.'
      OLLAMA_URL="http://127.0.0.1:$closed_port" PATH="$TMPDIR/stub:$PATH" run "$session_hook" '{"source":"resume"}'
      grep -q 'still starting' "$hook_out" || fail 'I: session-start did not say the embedder is still starting.'
      [ "$(strikes)" -eq 0 ] || fail "I: session-start counted an activating embedder as $(strikes) strike(s); want 0."

      # S. The resident service -- kg-recall-service, the binary its unit
      #    runs. Same rules, its own smaller budget (4s here, as the unit's
      #    default), and the 200/503 protocol both callers depend on.
      svc_pids=""
      trap 'kill "$srv" $svc_pids 2>/dev/null || true' EXIT
      svc_start() {
        local p
        p=$(free_port)
        env KG_RECALL_PORT="$p" KG_RECALL_BUDGET=4 KG_BREAKER_COOLDOWN=300 "$@" \
          ${kgPackage}/bin/kg-recall-service </dev/null >>"$TMPDIR/svc.log" 2>&1 &
        svc_pids="$svc_pids $!"
        for _ in $(seq 1 100); do
          if curl -sf --max-time 1 "http://127.0.0.1:$p/health" >/dev/null 2>&1; then
            svc_url="http://127.0.0.1:$p/recall"
            return 0
          fi
          sleep 0.1
        done
        fail 'S: kg-recall-service never answered /health.' "$(cat "$TMPDIR/svc.log")"
      }
      # post JSON -> code, ms; body in hook_out; requests in req_log.
      post() {
        : > "$req_log"
        local s e
        s=$(date +%s%3N)
        code=$(curl -s --max-time 30 -o "$hook_out" -w '%{http_code}' --data-binary "$1" "$svc_url" || true)
        e=$(date +%s%3N)
        ms=$((e - s))
        echo "  kg-recall-service $1 -> HTTP $code in ''${ms}ms"
      }

      svc_start
      rm -f "$breaker"
      post '{"prompt":"hi"}'
      if [ "$code" != 200 ] || [ -s "$hook_out" ]; then
        fail "S0: a too-short prompt got HTTP $code; want 200 and an empty body."
      fi
      post "$prompt"
      [ "$code" = 503 ] || fail "S1: a stalled recall got HTTP $code; want 503 (stderr, exit 1)."
      [ "$ms" -le 6000 ] || fail "S1: the service took ''${ms}ms on a stalled recall; its budget is 4s."
      grep -q 'did not finish inside the 4s budget' "$hook_out" || fail 'S1: the service did not report its budget cutting the recall off.'
      [ "$(strikes)" -eq 1 ] || fail "S1: one service timeout left $(strikes) strike(s); want 1."
      post "$prompt"
      [ "$(strikes)" -ge 2 ] || fail 'S2: a second service timeout did not trip the breaker.'
      post "$prompt"
      if [ "$code" != 503 ] || ! grep -q 'recall paused' "$hook_out"; then
        fail "S3: with the breaker open the service answered HTTP $code without the notice."
      fi
      [ "$ms" -le "$SKIP_CEILING_MS" ] || fail "S3: the service took ''${ms}ms with the breaker open."
      [ "$(asked)" -eq 0 ] || fail 'S3: the service asked the backend with the breaker open.'

      # S4. The shell hook really takes the service path when it answers:
      #     "4s" in its message is the service's budget, not the hook's 6s.
      rm -f "$breaker"
      KG_RECALL_URL="$svc_url" run "$prompt_hook" "$prompt"
      [ "$rc" -eq 1 ] || fail "S4: prompt hook via the service exited $rc; want 1."
      grep -q 'inside the 4s budget' "$hook_err" || fail 'S4: the prompt hook did not take its answer from the service.'
      [ "$ms" -le "$PROMPT_CEILING_MS" ] || fail "S4: prompt hook via the service took ''${ms}ms."

      # S5. A missing model is a hard failure through the service too.
      svc_start EMBED_MODEL=no-such-model
      rm -f "$breaker"
      post "$prompt"
      if [ "$code" != 503 ] || ! grep -q 'ollama pull' "$hook_out"; then
        fail "S5: a missing model got HTTP $code without the pull hint."
      fi
      [ "$(strikes)" -ge 2 ] || fail 'S5: a missing model did not trip the breaker at once through the service.'

      echo 'kg read hooks stay inside their budgets.'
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
  # Since 2026-11-30 it also requires, per resident model, one short (8-64
  # word) and one long (>=1024 word) warm-up embed: a fresh runner's
  # first-use costs, 1.1-2.6s each, measured on exactly those lengths. See
  # ollama-gpu-library-has-native-sass for the table and the mutation matrix.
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
      loaded = []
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
              if self.path == "/api/ps":
                  vram = int(open(sys.argv[2]).read())
                  ms = [{"name": m if ":" in m else m + ":latest", "size_vram": vram} for m in loaded]
                  self._send(200, json.dumps({"models": ms}).encode())
              else:
                  self._send(200, b'{"version":"0.0.0"}')
          def do_POST(self):
              raw = self.rfile.read(int(self.headers.get("content-length") or 0))
              log.write(json.dumps({"path": self.path, "body": raw.decode()}) + "\n")
              log.flush()
              if self.path == "/api/pull":
                  self._send(200, b'{"status":"success"}\n')
              elif self.path == "/api/embed":
                  loaded.append(json.loads(raw)["model"])
                  self._send(200, b'{"embeddings":[[0.1]]}')
              else:
                  self._send(404, b"{}")
          def log_message(self, *a):
              pass
      http.server.ThreadingHTTPServer(("127.0.0.1", 11434), H).serve_forever()
      PY
      # Closed descriptors: a background job holding the builder's stdout
      # would keep the build open after this script exits.
      echo 323150151 > vram
      python3 fake.py requests.log vram </dev/null >server.log 2>&1 &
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
      def words(e):
          i = e.get("input")
          return len(i.split()) if isinstance(i, str) else 0
      for m in want:
          hits = [e for e in embeds if e.get("model") == m]
          if not hits:
              bad.append(f"{m}: never loaded (no /api/embed request for it)")
          elif not any(type(e.get("keep_alive")) is int and e["keep_alive"] == -1 for e in hits):
              bad.append(f"{m}: loaded with keep_alive={hits[-1].get('keep_alive')!r}, not -1;"
                         " Ollama will unload it and a prompt pays the reload")
          # The first-use costs a fresh runner pays even with native GPU code
          # fell on a 19-token input and on 724-1421-token ones, never on the
          # 1-word load request (see my.ollama.warmupInputWords). These bounds
          # are this guard's own, not the option's, so emptying the option
          # cannot move them.
          n = sorted(words(e) for e in hits)
          if not any(8 <= w <= 64 for w in n):
              bad.append(f"{m}: no short (8-64 word) warm-up embed; got word counts {n}."
                         " The first ~19-token prompt after boot pays 1.1-2.6s")
          if not any(w >= 1024 for w in n):
              bad.append(f"{m}: no long (>=1024 word) warm-up embed; got word counts {n}."
                         " The first long prompt after boot pays 1.1-2.3s")
      if bad:
          print("GUARD: ollama-models does not pin and warm the resident models:")
          for b in bad:
              print("       " + b)
          sys.exit(1)
      print("ollama-models pins", want)
      PY

      # The same load, but the server put the models on the CPU -- what a
      # failed GPU discovery looks like from outside (4 of 12 starts in the
      # 2026-10/11 journal, once for 11 days unnoticed). It must not pass.
      echo 0 > vram
      rc=0
      OLLAMA_HOST=127.0.0.1:11434 timeout 120 "$script" >cpu.log 2>&1 || rc=$?
      if [ "$rc" -eq 0 ]; then
        fail 'ollama-pull-models exits 0 when the resident models run on the CPU (size_vram 0).' \
          'A failed GPU discovery must fail this unit, or it goes unnoticed for days.'
      fi
      if ! grep -q 'on the CPU' cpu.log; then
        fail "ollama-pull-models failed (exit $rc) on CPU-resident models without saying why:" "$(cat cpu.log)"
      fi
      touch $out
    '';
}
