{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.my.claudeKg;
  pkg = pkgs.callPackage ./package.nix {};
  dataDir = "${config.home.homeDirectory}/.local/share/claude-kg";
  # Dedicated user-defined docker network, shared with modules/searxng. See
  # lib/docker-network.nix for why the default bridge is not used.
  dockerNet = import ../../lib/docker-network.nix {
    inherit pkgs;
    inherit (cfg) dockerBin;
  };

  # Preamble for the SESSION-START hook. It used to be shared with the prompt
  # hook too; that one dropped it on 2026-12-01 (a round trip per prompt to
  # learn what the recall's own error already says -- see kg_hook.py), and
  # the classification below moved into kg_hook._classify for it.
  #
  # Why this exists. Recall needs two backends -- Qdrant for the vectors and
  # Ollama for the query embedding -- and until this was written the hooks
  # noticed neither. kg_server.py's httpx client has a 120s timeout, sized for
  # a legitimate cold model load, and kg-prompt-recall-hook wrapped the whole
  # round trip in `2>/dev/null ... || true` and then treated an empty result as
  # "nothing relevant". Three silencers on one line. MEASURED against this box:
  #
  #   embedder live               6.4s, 693 bytes of recall, exit 0
  #   OLLAMA_URL -> refused port  123.5s, ZERO bytes, exit 0
  #   OLLAMA_URL -> black hole    124.7s, ZERO bytes, exit 0
  #
  # Note the refused port hangs just as long as the black hole: under WSL2 a
  # connection to an unbound localhost port is not refused promptly, so "it
  # will fail fast because nothing is listening" is false here. Both failures
  # were indistinguishable from success, and both cost more than the hook's
  # entire Claude Code budget -- so on a rebuilt WSL with no Ollama, every
  # prompt paid a full minute of dead wait and got nothing, silently.
  #
  # `kg stats` cannot stand in for this check: it only counts Qdrant points,
  # and the "embed_model" it reports is the configured env var echoed back,
  # never a probe result. It returns exit 0 with the embedder unreachable
  # (verified).
  #
  # So: classify the embedder in probeTimeout seconds before spending anything,
  # and keep the three states that used to collapse into one distinct --
  # unreachable, up-but-missing-the-model, and a real error from recall itself.
  # Sets: ollama_url, embed_model, embed_detail, and embed_state:
  # ok | unreachable | model-missing | starting (unreachable, but the ollama
  # unit says it is still activating).
  #
  # Needs hookClock (below) first: the probe gets probeTimeout seconds or what
  # is left of the hook's budget, whichever is smaller.
  embedProbe = ''
    ollama_url="''${OLLAMA_URL:-${cfg.ollamaUrl}}"
    ollama_url="''${ollama_url%/}"
    embed_model="''${EMBED_MODEL:-${cfg.embedModel}}"
    embed_state=ok
    embed_detail=""
    probe_out=""
    probe_secs="$(cap_secs ${toString (cfg.probeTimeout * 1000)})"
    # --connect-timeout AND --max-time: a black-holed address never completes
    # the handshake, an overloaded one connects and then stalls. Both must be
    # bounded or the probe becomes the thing it was added to prevent.
    if ! probe_out="$(curl -sS --connect-timeout "$probe_secs" \
      --max-time "$probe_secs" "$ollama_url/api/tags" 2>&1)"; then
      embed_state=unreachable
      embed_detail="$probe_out"
    elif ! printf '%s' "$probe_out" | jq -e . >/dev/null 2>&1; then
      embed_state=unreachable
      embed_detail="non-JSON response from $ollama_url/api/tags (something else owns that port?)"
    elif ! printf '%s' "$probe_out" \
      | jq -e --arg m "''${embed_model%%:*}" 'any(.models[]?.name; startswith($m))' >/dev/null 2>&1; then
      embed_state=model-missing
    fi
    # Not answering because it is still STARTING is not an outage. After a WSL
    # boot the first session often beats Ollama to its port, and reporting
    # that as "unreachable" paused recall for the whole cooldown after every
    # boot. Best-effort: no systemctl or no user bus reads as "not starting".
    if [ "$embed_state" = unreachable ] \
      && [ "$(systemctl --user is-active ollama 2>/dev/null || true)" = activating ]; then
      embed_state=starting
    fi
  '';

  # One deadline per hook run, shared by every step in it.
  #
  # Why a deadline and not per-step timeouts. Until this was written each step
  # had its own ceiling -- a 2s probe, then a 45s (prompt) or 30s (session
  # start) recall, with an unbounded `kg stats' in between at session start --
  # and the hook cost their SUM. Six weeks of Windows transcripts, measured
  # 2026-11-30: 1,765 UserPromptSubmit runs, 350 of them "recall timed out
  # after 45s", and over the last two weeks a p50 of 46s -- nearly every prompt
  # blocked for 45s and injected nothing. SessionStart was cancelled outright
  # at its 45s hook timeout on 10 of 34 runs, with `kg stats' measured once
  # at 27.3s that day (a cold Python env). A per-step ceiling bounds each step; only a deadline
  # bounds the hook, which is the number the user actually waits on.
  #
  # So each step is given what is LEFT of the budget (or less, for the probes)
  # and the hook as a whole cannot outlive budget + timeout's 1s kill grace.
  # Recall is the step that gets whatever remains, because it is the one
  # worth waiting for; a recall that does not fit is reported, not waited out.
  #
  # cap_secs never returns 0, and that is load-bearing: for BOTH GNU timeout
  # and curl --max-time a duration of 0 means "no limit at all", so a budget
  # that ran out exactly would otherwise turn into an unbounded step. The 1ms
  # floor makes an exhausted budget fail at once instead.
  hookClock = budget: ''
    now_ms() { date +%s%3N; }
    hook_budget=${toString budget}
    hook_deadline=$(( $(now_ms) + hook_budget * 1000 ))
    # The smaller of $1 milliseconds and what is left of the budget, as the
    # decimal seconds timeout and curl take. Floored at 1ms -- see above.
    cap_secs() {
      local ms left
      ms="$1"
      left=$(( hook_deadline - $(now_ms) ))
      if [ "$left" -lt "$ms" ]; then ms="$left"; fi
      if [ "$ms" -lt 1 ]; then ms=1; fi
      printf '%d.%03d' $(( ms / 1000 )) $(( ms % 1000 ))
    }
  '';

  # Circuit breaker shared by BOTH read-side hooks (and both callers -- the
  # WSL and Windows sessions run the same binaries against the same backends,
  # so they share the one stamp file too).
  #
  # The deadline above caps what one failure costs. Without this, a backend
  # that is down still costs that much on EVERY prompt, and the failure has
  # already been reported. So failures are recorded here as
  # "<epoch> <strikes> <reason>", and once a stamp younger than
  # breakerCooldown carries two strikes, both hooks skip the backends
  # entirely: ~0s, and a one-line notice saying why and how to retry at once.
  # The first run after the cooldown is a normal attempt; success removes the
  # stamp, failure starts the clock again. That bounds a dead backend at one
  # budget per cooldown instead of one budget per prompt.
  #
  # A HARD failure -- embedder missing its model, Qdrant not answering, the
  # recall crashing -- is two strikes at once: nothing about the next prompt
  # will be different. A TIMEOUT is one, and so (since 2026-12-01) is an
  # embedder that does not answer at all: after a WSL boot that is usually
  # Ollama not having bound its port YET, and calling it a hard failure paused
  # recall for the full cooldown after every boot. One whose unit is still
  # `activating' is no strike at all. kg_hook.py applies the same rules and
  # writes the same stamp file, for the resident service and the fallback. Timeouts must count,
  # because the 350 above were all "with the embedder answering", a backend up
  # and too slow, which is exactly what the probe cannot catch. But one slow
  # recall is not an outage: measured against the live backend on 2026-11-30,
  # the same recall took 3.6s and then 6.4s a minute later. Tripping on a
  # single timeout would turn that jitter into five minutes without recall, so
  # a slow backend gets a second attempt and trips only if it misses again
  # within the cooldown. A cold model load (9-22s typical after an Ollama
  # restart, 164s seen) costs at most two budgets and one cooldown: the timed
  # out requests still make Ollama load the model, and kg_server.py keeps it
  # resident afterwards, so the retry after the cooldown finds it warm.
  #
  # Every write here is best-effort (`|| return 0'): a read-only or full cache
  # directory must cost the breaker, never the hook.
  breaker = ''
    breaker_dir="''${XDG_CACHE_HOME:-''${HOME:-/tmp}/.cache}/claude-kg"
    breaker_file="$breaker_dir/read-hook-breaker"
    breaker_cooldown=${toString cfg.breakerCooldown}
    breaker_strikes=0
    breaker_open=0
    breaker_left=0
    breaker_reason=""
    if [ -r "$breaker_file" ]; then
      b_epoch=""
      b_strikes=""
      b_reason=""
      { read -r b_epoch b_strikes b_reason || true; } < "$breaker_file"
      case "$b_epoch:$b_strikes" in
        *[!0-9:]* | :* | *:) ;;
        *)
          b_age=$(( $(date +%s) - b_epoch ))
          if [ "$b_age" -ge 0 ] && [ "$b_age" -lt "$breaker_cooldown" ]; then
            breaker_strikes="$b_strikes"
            breaker_left=$(( breaker_cooldown - b_age ))
            breaker_reason="''${b_reason:-unknown failure}"
            if [ "$breaker_strikes" -ge 2 ]; then breaker_open=1; fi
          fi
          ;;
      esac
    fi
    # breaker_strike N REASON: add N strikes (2 = hard failure, 1 = timeout).
    breaker_strike() {
      local tmp reason strikes
      strikes=$(( breaker_strikes + $1 ))
      reason="$(printf '%s' "$2" | tr '\n\t' '  ' | head -c 200)" || true
      mkdir -p "$breaker_dir" 2>/dev/null || return 0
      tmp="$(mktemp "$breaker_dir/.read-hook-breaker.XXXXXX" 2>/dev/null)" || return 0
      if ! printf '%s %s %s\n' "$(date +%s)" "$strikes" "$reason" > "$tmp"; then
        rm -f "$tmp"
        return 0
      fi
      mv -f "$tmp" "$breaker_file" 2>/dev/null || rm -f "$tmp"
    }
    # What a failure costs from here on, for the failure's own message.
    breaker_consequence() {
      if [ $(( breaker_strikes + $1 )) -ge 2 ]; then
        printf 'pausing recall for %ss' "$breaker_cooldown"
      else
        printf 'will retry next time'
      fi
    }
  '';
  # Separate because only the session-start hook clears the stamp itself: the
  # prompt hook's successes happen inside kg_hook.py (service or fallback),
  # which clears it there, and shellcheck refuses a function nothing calls.
  breakerClear = ''
    breaker_clear() { rm -f "$breaker_file" 2>/dev/null || true; }
  '';

  # Read side of memory (the write side is the kg-capture SessionEnd hook below).
  # SessionStart: inject a graph summary + a recall seeded on the repo name, plus a
  # standing directive.
  kgSessionStartHook = pkgs.writeShellApplication {
    name = "kg-session-start-hook";
    runtimeInputs = [pkg pkgs.jq pkgs.coreutils pkgs.git pkgs.curl];
    text = ''
      # Claude Code names the trigger in .source: startup, resume, clear, compact
      # or fork. compact is skipped outright - it fires repeatedly inside one
      # long session, and re-running the whole kg round trip to re-inject text
      # that is already in context buys nothing.
      #
      # resume and fork get the primer and the embedder probe, and nothing
      # else. Both reopen a transcript that already carries the stats line and
      # the repo digest this hook injected when that session started, so the
      # Qdrant counts and the recall would re-buy text that is in context - and
      # they were the costly half: on the Windows side 3 of 5 resumes and the
      # one fork were cancelled at the old 45s hook timeout, losing the primer
      # too. The probe stays because it is cheap and bounded and is what tells
      # this session that the embedder has gone away since.
      #
      # Every other value, including an unrecognised or absent one, gets the
      # full primer: staying silent when memory was wanted is a worse failure
      # than paying for it twice.
      #
      # This hook historically read no stdin at all, so the read is guarded -
      # run by hand on a terminal it must print the primer, not block on an
      # empty pipe until the hook timeout kills it.
      hook_source=""
      if [ ! -t 0 ]; then
        hook_source="$(jq -r '.source // empty' 2>/dev/null || true)"
      fi
      if [ "$hook_source" = "compact" ]; then exit 0; fi

      ${hookClock cfg.sessionStartBudget}
      ${breaker}
      ${breakerClear}

      printf '## Knowledge graph (claude-kg) is ACTIVE for this session\n'
      printf 'Before non-trivial work, call kg_recall on the task topic; when you learn a durable, reusable fact, persist it with kg_upsert_entity / kg_add_observations and link with kg_relate. Do not re-derive what the graph already knows.\n\n'

      # This hook must exit 0 to have its stdout injected at all: a non-zero
      # SessionStart hook gets its stdout DISCARDED, which would throw away the
      # primer along with the warning. So the degraded-state report goes on
      # stdout, phrased as an instruction to surface it -- that is the channel
      # that actually reaches the user for this event. The per-prompt hook,
      # which has no primer to protect, uses stderr + a non-zero exit instead.

      # A recent failure already measured the backends; do not pay to measure
      # them again. See `breaker' for the cooldown and why it exists.
      if [ "$breaker_open" -eq 1 ]; then
        printf 'DEGRADED: knowledge-graph reads are paused for another %ss after a failure: %s.\n' \
          "$breaker_left" "$breaker_reason"
        printf 'No repo digest this session. TELL THE USER this, in your first reply; once the backend is fixed, running: rm %s re-enables the hooks at once.\n' \
          "$breaker_file"
        exit 0
      fi

      ${embedProbe}

      case "$embed_state" in
        unreachable)
          printf 'DEGRADED: the knowledge-graph embedder is NOT REACHABLE at %s (%s).\n' \
            "$ollama_url" "''${embed_detail:-no response}"
          printf 'Semantic recall and kg_recall/kg_search are unavailable this session; only exact lookups will work.\n'
          printf 'TELL THE USER this, in your first reply, and that the fix is: systemctl --user start ollama\n\n'
          # ONE strike, like a timeout: an embedder that does not answer the
          # probe may answer a second later (see embedProbe), so the next
          # prompt tries again and only a second miss pauses recall.
          breaker_strike 1 "embedder unreachable at $ollama_url"
          ;;
        starting)
          printf 'NOTE: the knowledge-graph embedder at %s is still starting (the ollama unit is activating); recall will work once it is up. Nothing to fix.\n\n' \
            "$ollama_url"
          ;;
        model-missing)
          printf 'DEGRADED: the embedder at %s is running but has no "%s" model, so nothing can be embedded.\n' \
            "$ollama_url" "$embed_model"
          printf 'TELL THE USER this, in your first reply, and that the fix is: ollama pull %s\n\n' "$embed_model"
          breaker_strike 2 "embedder has no $embed_model model"
          ;;
      esac

      case "$hook_source" in
        resume | fork) exit 0 ;;
      esac

      # The graph's size, asked of Qdrant directly rather than through
      # `kg stats'. The numbers are the same two point counts kg_stats() makes;
      # what `kg stats' adds is a Python interpreter importing httpx and the MCP
      # SDK, plus a collection-existence round trip, before the first count is
      # even sent. Measured 2026-11-30: `kg stats' 3.5-5.4s, and 27.3s once
      # from a cold Python env (the kg-recall-latency work brings it to
      # ~0.7s warm), against 0.02-1.1s for each count here. It is
      # also the Qdrant liveness check, so it gets the probe's bound.
      #
      # The collection names are kg_server.py's ENTITIES and RELATIONS
      # constants. If those are ever renamed, this degrades to "graph not yet
      # initialised" rather than failing -- the recall below still runs.
      qdrant_url="''${QDRANT_URL:-${cfg.qdrantUrl}}"
      qdrant_url="''${qdrant_url%/}"
      # Runs in a command substitution, i.e. a subshell, so it reports by
      # exit status rather than by setting a variable: 1 = no answer,
      # 2 = answered without a count.
      qdrant_count() {
        local out secs
        secs="$(cap_secs ${toString (cfg.probeTimeout * 1000)})"
        out="$(curl -sS --connect-timeout "$secs" --max-time "$secs" \
          -X POST -H 'Content-Type: application/json' -d '{"exact":true}' \
          "$qdrant_url/collections/$1/points/count" 2>/dev/null)" || return 1
        printf '%s' "$out" | jq -er '.result.count' 2>/dev/null || return 2
      }
      qdrant_rc=0
      ents="$(qdrant_count entities)" || qdrant_rc=$?
      if [ "$qdrant_rc" -eq 0 ]; then
        rels="$(qdrant_count relations)" || qdrant_rc=$?
      fi
      if [ "$qdrant_rc" -eq 0 ]; then
        printf 'Graph: %s entities, %s relations.\n' "$ents" "$rels"
      elif [ "$qdrant_rc" -eq 2 ]; then
        # Reached, but no counts: a fresh install whose collections the first
        # kg call has not created yet. Not an outage, so no breaker.
        printf 'Graph: not yet initialised at %s.\n' "$qdrant_url"
      else
        printf 'DEGRADED: Qdrant is not reachable at %s, so the graph itself is offline.\n' "$qdrant_url"
        printf 'TELL THE USER this, in your first reply, and that the fix is: systemctl --user start qdrant\n'
        breaker_strike 2 "qdrant unreachable at $qdrant_url"
        exit 0
      fi

      # No embedder means no query vector, so skip the recall rather than spend
      # the hook budget proving it again.
      if [ "$embed_state" != "ok" ]; then exit 0; fi

      # Seed the digest on the repository, not the working directory. Claude
      # Code on Windows starts in C:\Users\brona, so basename "$PWD" was
      # "brona" and the recall came back as generic facts about the user -
      # noise, injected into every session. Outside a repository there is no
      # meaningful key at all, so print the stats line and stop there.
      if root="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$root" ]; then
        proj="$(basename "$root")"
        # `recall_rc=$?` on its own line, NOT `kg recall | jq` -- a pipeline
        # reports the exit code of its LAST command, so piping straight into jq
        # would report jq's success and discard kg's failure. That defect is
        # exactly what made this hook unable to tell a dead backend from an
        # empty graph.
        #
        # The recall gets whatever is left of the budget. `-k 1': a recall
        # that ignores SIGTERM is SIGKILLed a second later (exit 137), so the
        # hook cannot outlive its budget by more than that.
        recall_rc=0
        recall_secs="$(cap_secs $(( hook_budget * 1000 )))"
        recall_err="''${TMPDIR:-/tmp}/kg-session-start-err.$$"
        recall_raw="$(timeout -k 1 "$recall_secs" \
          kg recall "$proj" 5 1 2>"$recall_err")" || recall_rc=$?
        if [ "$recall_rc" -ne 0 ]; then
          if [ "$recall_rc" -eq 124 ] || [ "$recall_rc" -eq 137 ]; then
            breaker_note="$(breaker_consequence 1)"
            printf 'DEGRADED: recall did not finish inside the %ss session-start budget, even though the embedder answered.\n' \
              "$hook_budget"
            breaker_strike 1 "recall exceeded the ''${hook_budget}s budget with the embedder answering"
          else
            breaker_note="$(breaker_consequence 2)"
            printf 'DEGRADED: recall failed (kg recall exited %s): %s\n' \
              "$recall_rc" "$(head -c 300 "$recall_err" | tr '\n' ' ')"
            breaker_strike 2 "kg recall exited $recall_rc"
          fi
          printf 'TELL THE USER the graph read path is broken (the hooks are %s).\n' "$breaker_note"
          rm -f "$recall_err"
          exit 0
        fi
        rm -f "$recall_err"
        breaker_clear
        digest="$(printf '%s' "$recall_raw" \
          | jq -r '[.seeds[]? | "- " + .name + " (" + (.type // "?") + "): " + ((.observations[0].text // "") | .[0:160])] | .[0:5] | join("\n")' 2>/dev/null || true)"
        if [ -n "$digest" ]; then
          printf '\nPossibly relevant to "%s":\n%s\n' "$proj" "$digest"
        fi
      fi
    '';
  };

  # UserPromptSubmit: recall on the actual prompt text and inject a compact digest, so
  # relevant prior memory is in context every turn regardless of tool-call behaviour.
  # Skips slash commands and very short prompts to limit noise/cost.
  #
  # The recall itself lives in kg_hook.py, ONE implementation with two callers:
  # kg-recall-service (resident, below) and `kg prompt-hook' (a fresh process).
  # This script is the cheap shell around them. It does the parts that must not
  # cost a Python start -- the filters and an open breaker -- then asks the
  # service, and runs `kg prompt-hook' itself only when the service does not
  # answer. Measured from Windows: 2.0-2.3s through wsl.exe and a fresh Python,
  # of which ~0.78s was the crossing and ~1-1.35s the import; the Windows hook
  # now reaches the service with curl.exe and skips both (see windowsService on
  # the hook entry below). WSL sessions save the import the same way here.
  #
  # `--direct' skips the service attempt. The Windows wrapper passes it: it has
  # just failed to reach the same port, and inside WSL a connection to a port
  # nobody listens on is not refused promptly -- it hangs until the connect
  # timeout (measured 2026-12-01: the full 3s of a --connect-timeout 3) -- so
  # asking again would only spend the fallback's budget.
  kgPromptRecallHook = pkgs.writeShellApplication {
    name = "kg-prompt-recall-hook";
    runtimeInputs = [pkg pkgs.jq pkgs.coreutils pkgs.curl];
    text = ''
      input="$(cat)"
      prompt="$(printf '%s' "$input" | jq -r '.prompt // empty')"
      if [ -z "$prompt" ]; then exit 0; fi
      case "$prompt" in
        /*) exit 0 ;;
      esac
      if [ "''${#prompt}" -lt 12 ]; then exit 0; fi

      ${hookClock cfg.promptBudget}
      ${breaker}

      # Exit 1, NOT 2. For UserPromptSubmit, Claude Code treats exit 2 as
      # "block this prompt" -- a dead embedder must never stop the user from
      # working. Any other non-zero exit is a non-blocking error whose stderr
      # is surfaced to the user, which is precisely the wanted behaviour: the
      # turn proceeds without recall, and the user is told why instead of
      # silently losing a minute per prompt.
      #
      # That holds for the breaker too. Skipping the backends while it is open
      # costs nothing, but saying nothing would make "paused after a failure"
      # look exactly like "the graph had nothing relevant", which is the
      # silence this hook was rewritten to end. One line, every turn, until
      # the cooldown lapses or the stamp is removed.
      if [ "$breaker_open" -eq 1 ]; then
        printf 'claude-kg: recall paused for %ss more after: %s - no recall this turn. Retry now: rm %s\n' \
          "$breaker_left" "$breaker_reason" "$breaker_file" >&2
        exit 1
      fi

      # 1. The resident service. 200 = its body is this hook's stdout, 503 =
      #    its body is this hook's stderr line (it has already recorded any
      #    strike); see kg_recall_service.py. Anything else -- nothing
      #    listening, a wedged or crashed service -- falls through to running
      #    the recall here, with whatever is left of the budget.
      #    KG_RECALL_URL overrides the address; set empty, it skips the service
      #    (checks/ollama.nix uses both).
      recall_url="''${KG_RECALL_URL-http://127.0.0.1:${toString cfg.recallPort}/recall}"
      if [ "''${1:-}" != "--direct" ] && [ -n "$recall_url" ]; then
        svc_body="''${TMPDIR:-/tmp}/kg-prompt-recall-svc.$$"
        svc_code="$(curl -s --connect-timeout 0.5 \
          --max-time "$(cap_secs ${toString ((cfg.serviceBudget + 1) * 1000)})" \
          -o "$svc_body" -w '%{http_code}' -H 'Content-Type: application/json' \
          --data-binary @- "$recall_url" <<<"$input")" || true
        case "$svc_code" in
          200)
            cat "$svc_body"
            rm -f "$svc_body"
            exit 0
            ;;
          503)
            cat "$svc_body" >&2
            rm -f "$svc_body"
            exit 1
            ;;
        esac
        rm -f "$svc_body"
      fi

      # 2. The same recall in a fresh process. kg_hook reports and records its
      #    own outcome and exits 0 or 1; it is handed the deadline 300ms early
      #    so that it, not `timeout', normally says "did not finish". The
      #    `timeout' is the backstop for a Python that cannot even get that
      #    far (a cold import on a loaded box), and `-k 1' SIGKILLs one that
      #    ignores SIGTERM (exit 137) a second later.
      #
      #    Exit code read from the command itself, never from the tail of a
      #    pipeline, and stderr left alone: it is the only evidence of why.
      recall_rc=0
      recall_secs="$(cap_secs $(( hook_budget * 1000 )))"
      timeout -k 1 "$recall_secs" \
        kg prompt-hook "$(( hook_deadline - 300 ))" "$hook_budget" "$breaker_cooldown" <<<"$input" \
        || recall_rc=$?
      case "$recall_rc" in
        0 | 1) exit "$recall_rc" ;;
        124 | 137)
          printf 'claude-kg: recall did not finish inside the %ss budget - no recall this turn, %s.\n' \
            "$hook_budget" "$(breaker_consequence 1)" >&2
          breaker_strike 1 "recall exceeded the ''${hook_budget}s budget"
          exit 1
          ;;
        *)
          printf 'claude-kg: recall FAILED (kg prompt-hook exited %s) - no recall for %ss.\n' \
            "$recall_rc" "$breaker_cooldown" >&2
          breaker_strike 2 "kg prompt-hook exited $recall_rc"
          exit 1
          ;;
      esac
    '';
  };

  # Windows bridge for the SessionEnd capture hook. Claude Code running natively
  # on Windows reaches these hooks through `wsl.exe`, so its payload carries
  # Windows paths (C:\Users\...\transcript.jsonl) that kg-capture-hook cannot
  # stat — it would fail its `[ ! -f "$transcript" ]` guard and exit 0 silently,
  # leaving Windows sessions permanently uncaptured. Rewrite drive-letter paths
  # to their /mnt equivalents before handing the payload to the real hook.
  #
  # The read-side hooks (session-start, prompt-recall) need no such shim: they
  # only query Qdrant/Ollama and touch no caller-supplied path.
  kgCaptureHookWin = pkgs.writeShellApplication {
    name = "kg-capture-hook-win";
    # python3 only: kg-capture-hook is invoked by absolute store path, and
    # nothing here calls a coreutils binary by a bare name.
    runtimeInputs = [pkgs.python3];
    text = ''
      # chr(92) rather than a backslash literal: this Python is nested inside a
      # Nix indented string inside a shell single-quoted string, where escaping
      # a backslash correctly through all three layers is a standing hazard.
      python3 -c '
      import json, sys
      BS = chr(92)

      def to_wsl(p):
          if not isinstance(p, str) or len(p) < 3 or p[1] != ":":
              return p
          if not p[0].isalpha():
              return p
          rest = p[2:].replace(BS, "/").lstrip("/")
          return "/mnt/" + p[0].lower() + "/" + rest

      try:
          d = json.load(sys.stdin)
      except Exception:
          sys.exit(0)
      for k in ("transcript_path", "cwd"):
          if k in d:
              d[k] = to_wsl(d[k])
      json.dump(d, sys.stdout)
      ' | ${pkg}/bin/kg-capture-hook
    '';
  };
in {
  options.my.claudeKg = {
    enable = lib.mkEnableOption "claude-kg local knowledge-graph MCP server + Qdrant";

    # Read by checks/ollama.nix so the guard inspects the script activation
    # actually installs, rather than a rebuild of the same source that could
    # drift from it. Internal and read-only: this is an OUTPUT of the module,
    # not a knob -- nothing outside the check set has any business setting it.
    # Same pattern as my.claudeCode.homeWriteGuardPackage.
    promptRecallHookPackage = lib.mkOption {
      type = lib.types.package;
      internal = true;
      readOnly = true;
      default = kgPromptRecallHook;
      description = "The built kg-prompt-recall-hook, exposed for the flake checks.";
    };
    # Same, for the session-start hook: checks/ollama.nix runs BOTH read-side
    # hooks against a stalling backend to prove they stay inside a budget.
    sessionStartHookPackage = lib.mkOption {
      type = lib.types.package;
      internal = true;
      readOnly = true;
      default = kgSessionStartHook;
      description = "The built kg-session-start-hook, exposed for the flake checks.";
    };
    # Same, for the package itself: checks/ollama.nix runs the installed
    # kg-recall-service against the stalling backend.
    package = lib.mkOption {
      type = lib.types.package;
      internal = true;
      readOnly = true;
      default = pkg;
      description = "The built claude-kg package, exposed for the flake checks.";
    };
    # Pinned by digest, not `:latest`. With a floating tag the version that
    # runs is whatever the daemon last pulled, so two machines (or one machine
    # before and after a `docker pull`) silently serve the graph from different
    # Qdrant releases -- and a storage-format change lands with no commit to
    # bisect. This is the image that was running when the pin was taken
    # (2026-11-23, `docker inspect claude-kg-qdrant`); bump it deliberately.
    # checks/service-binds.nix fails the build if the rendered unit runs an
    # unpinned reference.
    image = lib.mkOption {
      type = lib.types.str;
      default = "qdrant/qdrant@sha256:057ee3a8da769fe7310dd3537b4dc7583bf87a95ce8ac43c0af5a46bc580d1fc";
    };
    dockerBin = lib.mkOption {
      type = lib.types.str;
      default = "/usr/bin/docker";
      description = "Path to the docker CLI (talks to the system daemon).";
    };

    # These exist so the read-side hooks agree with kg_server.py about where
    # the backends are and what the embedder is called, without either side
    # having to hardcode it twice. The hooks still honour the OLLAMA_URL /
    # EMBED_MODEL / QDRANT_URL environment variables over these defaults --
    # that override is how the failure modes above were measured, how they can
    # be re-measured, and how checks/ollama.nix points the hooks at a fake.
    ollamaUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://localhost:11434";
      description = "Default embedder endpoint the read-side hooks probe. Overridden by $OLLAMA_URL.";
    };
    qdrantUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://localhost:6333";
      description = "Default Qdrant endpoint the session-start hook counts points at. Overridden by $QDRANT_URL.";
    };
    embedModel = lib.mkOption {
      type = lib.types.str;
      default = "nomic-embed-text";
      description = "Default embedding model the read-side hooks require. Overridden by $EMBED_MODEL.";
    };
    probeTimeout = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = ''
        Most seconds the read-side hooks spend on any one liveness question --
        is the embedder up, does Qdrant answer a count -- before doing anything
        expensive. Capped further by what is left of the hook's budget.
        Deliberately far below the budgets: the whole point is that an absent
        backend costs ~2s and says so, rather than 123s and silence.
      '';
    };

    # The numbers the user actually waits on. Each is a DEADLINE for the whole
    # hook run inside WSL -- probe, counts and recall together -- not a ceiling
    # on one step; see hookClock for why that distinction is the fix. The
    # Claude Code hook timeouts below are derived from these, so they cannot
    # be set inconsistently.
    #
    # Sized against the measured recall: `kg recall' took 4.2-4.5s natively on
    # 2026-11-30 (6.9s the same day under load), and the wsl.exe crossing adds
    # 0.5-0.8s on top for the Windows caller. So a healthy recall fits; a slow
    # one is cut off and reported instead of waited out. With the embedder
    # pinned resident (fix/kg-recall-latency) warm recall is ~1.1-1.8s
    # natively, and a dead backend makes `kg recall' itself fail in ~5.5s --
    # usually inside this budget, so it is reported as the hard failure it is
    # (and trips the breaker at once) rather than as a timeout.
    promptBudget = lib.mkOption {
      type = lib.types.ints.positive;
      default = 6;
      description = ''
        Seconds one UserPromptSubmit hook run may spend in total before giving
        up on recall and letting the turn proceed without it. Runs on EVERY
        prompt, so this is the worst-case latency a broken backend adds to each
        turn (plus up to 1s of kill grace and the wsl.exe crossing), and it
        stays "a few seconds" on purpose. The previous design spent up to 2s +
        45s here, and in practice did so on nearly every prompt.
      '';
    };
    sessionStartBudget = lib.mkOption {
      type = lib.types.ints.positive;
      default = 8;
      description = ''
        Seconds one SessionStart hook run may spend in total on probe, point
        counts and the repo recall. Somewhat above promptBudget because it runs
        once per session and does one more round trip; resume and fork use
        only the probe, so in practice they finish in well under a second.
      '';
    };
    recallPort = lib.mkOption {
      type = lib.types.port;
      default = 7717;
      description = ''
        Loopback port kg-recall-service listens on (127.0.0.1 only). Clear of
        Qdrant's 6333/6334, Ollama's 11434, and the 3700-3800 range ScottApp's
        e2e workers take. Windows reaches it at the same address through WSL's
        mirrored networking.
      '';
    };
    serviceBudget = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = ''
        Seconds kg-recall-service gives one recall before answering "did not
        finish". Below promptBudget because the service pays neither the
        Python start nor the wsl.exe crossing, and the Windows caller waits
        this plus 1s before falling back; warm, a recall takes well under 1s.
      '';
    };
    breakerCooldown = lib.mkOption {
      type = lib.types.ints.positive;
      default = 300;
      description = ''
        Seconds both read-side hooks skip the backends once the circuit
        breaker trips, printing a one-line notice instead. A hard failure
        (embedder unreachable or missing its model, Qdrant down, recall
        crashing) trips it at once; a recall timeout trips it only if a second
        one follows within this window. Bounds a dead backend at one budget per
        cooldown rather than one per prompt. Removing the stamp file the notice
        names ends it early.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # kg, kg-server, kg-capture, kg-seed, kg-reembed, kg-snapshot come from pkg.
    # The three hook wrappers are installed into home.packages as well, so they
    # have stable names in the home-path bin directory the Windows side crosses
    # into (~/.local/state/home-manager/gcroots/current-home/home-path/bin, not
    # ~/.nix-profile/bin, which is empty for seconds during every switch; see
    # windowsBinDir in modules/claude-code.nix): settings.json on this host is regenerated
    # on every switch and can safely reference /nix/store paths, but the Windows
    # one is merged rather than rewritten — a bare store path there would dangle
    # at the next rebuild. That is what the windowsProfileBin field on each
    # contributed hook below takes, and checks/windows-bridge.nix fails the build
    # if a store path reaches the Windows fragment anyway.
    home.packages = [pkg kgSessionStartHook kgPromptRecallHook kgCaptureHookWin];

    # Register the MCP server, the SessionEnd capture hook, the read-side recall hooks,
    # and the graph's usage section for ~/.claude/CLAUDE.md with Claude Code.
    my.claudeCode = {
      mcpServers.claude-kg = {
        type = "stdio";
        command = "${pkg}/bin/kg-server";
        # The graph is the shared memory of every Claude on this machine, so the
        # Windows half has to reach the SAME Qdrant collection rather than none.
        # This entry was hand-written in the Windows .claude.json before now,
        # which is why the recall hooks above crossed while nothing recorded that
        # the server itself had to. `pkg' puts kg-server in home.packages above.
        windowsProfileBin = "kg-server";
      };
      # Deliberately modest: kg-capture-hook detaches the extraction with
      # setsid and returns, so the hook's own runtime is a JSON parse and a
      # stat, NOT the minutes the capture itself takes. The budget only has to
      # cover that plus the wsl.exe crossing when the caller is Windows.
      sessionEndCommands = [
        {
          command = "${pkg}/bin/kg-capture-hook";
          # The Windows caller gets the shim, not the hook itself: see
          # kgCaptureHookWin above for what it rewrites and why. This line is
          # also what finally gives that wrapper a consumer inside the flake --
          # until now it was built here and referenced only from a hand-written
          # line in the Windows settings.json, so nothing in this repository
          # recorded that it was needed.
          windowsProfileBin = "kg-capture-hook-win";
          timeout = 30;
        }
      ];

      # Read side: prime each session with a recall, and recall per prompt.
      #
      # These Claude Code timeouts are now BACKSTOPS, never the mechanism. The
      # hooks enforce their own budgets (promptBudget, sessionStartBudget), so
      # a slow backend ends in a message from the hook; Claude Code's timeout
      # only fires if something outside that deadline hangs, and when it does
      # the kill is silent and -- for SessionStart -- throws the primer away.
      # So each is derived as budget + 1s kill grace + room for the crossing,
      # and the order "hook deadline first, Claude Code second" holds by
      # construction rather than by two numbers somebody keeps in step.
      #
      # The crossing room differs. A prompt arrives in a session whose distro
      # is already up: wsl.exe costs 0.5-0.8s (measured). SessionStart is
      # often the FIRST wsl.exe call after Windows boots, and starting the
      # distro is a cost paid before this hook's clock even starts, so it gets
      # more room -- a cancelled SessionStart loses the primer entirely.
      #
      # Keeping these SMALL is itself part of the fix, for the one failure no
      # in-script budget can touch: wsl.exe hanging before this script runs at
      # all (seen on 88 PreToolUse runs, Oct 26-Nov 12, at 45-94s each). Only
      # Claude Code's timeout bounds that, so at the old 60s/45s a hung
      # crossing cost a minute per prompt; at these values it costs 10s/20s.
      sessionStartCommands = [
        {
          command = "${kgSessionStartHook}/bin/kg-session-start-hook";
          # No shim needed: the read-side hooks touch no caller-supplied path,
          # so the Windows caller runs the same program under the same name.
          windowsProfileBin = "kg-session-start-hook";
          timeout = cfg.sessionStartBudget + 12;
        }
      ];
      userPromptSubmitCommands = [
        {
          command = "${kgPromptRecallHook}/bin/kg-prompt-recall-hook";
          windowsProfileBin = "kg-prompt-recall-hook";
          # Windows asks kg-recall-service directly with curl.exe, and crosses
          # with wsl.exe only when nothing answers -- `--direct' because the
          # crossing has just failed to reach that very port. Worst case is
          # the fallback: 1s connect + ~0.8s crossing + promptBudget + 1s kill
          # grace, inside the timeout below.
          windowsService = {
            url = "http://127.0.0.1:${toString cfg.recallPort}/recall";
            maxTime = cfg.serviceBudget + 1;
            fallbackArgs = ["--direct"];
          };
          timeout = cfg.promptBudget + 4;
        }
      ];
      claudeMdSections = [(builtins.readFile ./claude-md-section.md)];
    };

    # Runtime data lives outside the nix store (mutable Qdrant volumes + logs).
    home.activation.claudeKgDirs = lib.hm.dag.entryAfter ["writeBoundary"] ''
      ${pkgs.coreutils}/bin/mkdir -p "${dataDir}/qdrant" "${dataDir}/snapshots"
    '';

    # systemd.user is Linux-only — home-manager errors if these are set on a
    # non-Linux host. Gate them so the module's cross-platform parts (the kg
    # CLI + MCP registration above) still work if it's ever enabled on a Mac.
    systemd.user = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
      # One `services' set: statix (W20) refuses a third `services.<x>' key.
      services = {
        qdrant = {
          Unit = {
            Description = "Qdrant vector DB for claude-kg";
            After = ["network-online.target"];
          };
          Service = {
            Type = "exec";
            # The network step is NOT `-`-prefixed: if it cannot be created the
            # start must fail rather than proceed (lib/docker-network.nix).
            ExecStartPre = [
              "-${cfg.dockerBin} rm -f claude-kg-qdrant"
              "${dockerNet.ensure}/bin/docker-ensure-network-${dockerNet.name}"
            ];
            # Loopback only. Qdrant has NO authentication: a bare `-p 6333:6333`
            # publishes on 0.0.0.0 and [::], which -- with WSL mirrored
            # networking -- is the Windows host's LAN interface too, so anyone on
            # the network could read or delete the whole graph. Every legitimate
            # client is local: kg-server and the hooks in WSL (the Windows half
            # reaches them through wsl.exe), and cloudflared, which runs in WSL
            # and proxies qdrant.fosterthecode.com to 127.0.0.1:6333 behind
            # Cloudflare Access.
            #
            # IPv4 loopback alone is enough: in this distro `localhost` resolves
            # to 127.0.0.1 only (getent ahosts, 2026-11-23). Under mirrored
            # networking a 127.0.0.1-only WSL listener is still reachable from
            # Windows at 127.0.0.1 and at localhost (measured the same day).
            #
            # checks/service-binds.nix fails the build on any non-loopback
            # publish here.
            ExecStart = ''
              ${cfg.dockerBin} run --rm --name claude-kg-qdrant \
                --network ${dockerNet.name} \
                -p 127.0.0.1:6333:6333 -p 127.0.0.1:6334:6334 \
                -v ${dataDir}/qdrant:/qdrant/storage \
                -v ${dataDir}/snapshots:/qdrant/snapshots \
                -e QDRANT__TELEMETRY_DISABLED=true \
                ${cfg.image}
            '';
            ExecStop = "${cfg.dockerBin} stop claude-kg-qdrant";
            Restart = "on-failure";
            RestartSec = 5;
          };
          Install.WantedBy = ["default.target"];
        };

        # The resident recall behind both UserPromptSubmit hooks; see
        # kg_recall_service.py for the protocol and kgPromptRecallHook for the
        # fallback when it is down. No ordering on qdrant/ollama: it reports a
        # backend that is not up (or an ollama still activating) per request,
        # exactly as the fallback would, and must not wait out Ollama's long
        # boot-time activation before it can say so. Restarted on a switch that
        # changes it (sd-switch's default), which costs one prompt the fallback.
        kg-recall = {
          Unit.Description = "claude-kg resident UserPromptSubmit recall (127.0.0.1:${toString cfg.recallPort})";
          Service = {
            Type = "exec";
            ExecStart = "${pkg}/bin/kg-recall-service";
            Environment = [
              "KG_RECALL_PORT=${toString cfg.recallPort}"
              "KG_RECALL_BUDGET=${toString cfg.serviceBudget}"
              "KG_BREAKER_COOLDOWN=${toString cfg.breakerCooldown}"
              "OLLAMA_URL=${cfg.ollamaUrl}"
              "QDRANT_URL=${cfg.qdrantUrl}"
              "EMBED_MODEL=${cfg.embedModel}"
            ];
            Restart = "on-failure";
            RestartSec = 2;
          };
          Install.WantedBy = ["default.target"];
        };

        # Daily snapshot of all collections (replaces the old crontab entry).
        kg-snapshot = {
          Unit.Description = "claude-kg Qdrant snapshot + prune";
          # keep-old, for the reason set out on bench-refresh in
          # modules/bench-refresh.nix: sd-switch restarts an ACTIVE oneshot whose
          # unit changed and then waits on it against a 120s --timeout, and a
          # timeout aborts the rest of activation. This one is not always short.
          # Measured from its journal: 2026-11-17 through 11-23 every run took
          # 6m45s (03:17:50 -> 03:24:35/36); from 11-24 on, 9-22s. A switch inside
          # a 6m45s run fails activation AND kills a snapshot half written;
          # keep-old lets it finish and the next night's run uses the new unit.
          # Enforced by checks/switch-safety.nix.
          Unit."X-SwitchMethod" = "keep-old";
          Service = {
            Type = "oneshot";
            Environment = "CLAUDE_KG_DATA_DIR=${dataDir}";
            ExecStart = "${pkg}/bin/kg-snapshot";
          };
        };
      };
      timers.kg-snapshot = {
        Unit.Description = "Daily claude-kg snapshot";
        Timer = {
          OnCalendar = "*-*-* 03:17:00";
          Persistent = true;
        };
        Install.WantedBy = ["timers.target"];
      };
    };
  };
}
