# Guards: the Windows half of this machine gets what the flake says it gets.
#
# Claude Code runs natively on Windows here, against the same repositories,
# reading C:\Users\<winuser>\.claude\settings.json -- a file home-manager cannot
# reach and no check had ever looked at. modules/windows-bridge.nix now merges a
# managed fragment into it. These guards are what keep that fragment honest,
# because every failure mode it has is silent: the Windows side simply stops
# doing something the WSL side still does, and only a human comparing two files
# by hand would notice.
#
# checks/claude-settings.nix has asserted since it was written that
# ~/.claude/settings.json carries an empty `attribution' block, and it has always
# passed -- because the only settings.json it can see is the WSL one. Claude Code
# also runs NATIVELY ON WINDOWS here, against the same repositories, reading
# C:\Users\<winuser>\.claude\settings.json, which home-manager could not reach
# and no check had ever looked at. That file drifted: it lost the block, and
# commits and PRs made from a Windows session carried Co-Authored-By trailers and
# "Generated with Claude Code" footers that the identical work done from WSL did
# not. The rule was never relaxed and the guard never failed; the file simply
# was not in scope. This puts it in scope.
#
# It is a separate assertion rather than an extra line in claude-settings.nix
# because the two files are produced differently: the WSL one is a whole rendered
# settings.json, the Windows one is a managed FRAGMENT that
# modules/windows-bridge.nix merges into a file Claude Code also writes. Both
# ultimately read the same `attribution' definition in modules/claude-code.nix,
# so this guard is what proves the second consumer of that definition still gets
# it -- if the fragment stops carrying the block, the merge silently stops
# enforcing anything and nothing else would notice.
#
# Inputs, passed by checks/default.nix. Nothing in this file reads flake.nix's
# scope; if it is not in this list, it is not available here.
#   pkgs             -- `pkgsFor system` for the system being checked.
#   winSettingsText  -- the RENDERED text of the managed fragment for the Windows
#                       .claude/settings.json, taken from the evaluated home
#                       configuration
#                       (config.my.windowsBridge.files.claude-settings.text).
#                       Reading the built value rather than grepping
#                       modules/claude-code.nix is the point: the guard sees the
#                       bytes activation would actually merge.
#   winTargets       -- every `target' in config.my.windowsBridge.files, as a
#                       list of profile-relative paths.
#   lib              -- nixpkgs.lib.
#
# SHOWN FAILING. checks/dev-shell.nix already records what happens otherwise:
# the first cut of `devshell-stays-light' inspected the wrong thing, and a
# deliberate re-introduction of the regression sailed straight past it. A guard
# only ever observed passing has not been shown to guard anything -- and that is
# the specific hazard here, because `windows-bridge-attribution' was itself
# written in response to a guard that was green and meant nothing
# (checks/claude-settings.nix, which had only ever seen the WSL settings.json).
# Repeating that shape without testing it would have been the same bug twice.
#
# Each invariant below was therefore broken on purpose, the guard built alone,
# and its exit code read. All six were caught; none was missed:
#
#   MUTATION                                            GUARD THAT CAUGHT IT
#   windowsProfileBin rendered as a /nix/store path      no-store-paths      (1)
#   kg-capture-hook-win's windowsProfileBin set to null  claude-kg-hooks     (1)
#   .claude/CLAUDE.md target renamed away                claude-surfaces     (1)
#   .claude/skills + agents targets renamed away         claude-surfaces     (1)
#   .claude/statusline-command.sh target renamed away    claude-surfaces     (1)
#   attribution replaced with a Co-Authored-By trailer   attribution         (1)
#
# Re-run one by editing the named source, then:
#   nix build .#checks.x86_64-linux.<guard> --no-link; echo $?
# Read the exit code. Do not grep the output for a success string -- that is the
# failure mode modules/emacs/vanilla/verify.sh names in its own header.
#   homeWriteGuard   -- the built home-root guard package, the same derivation
#                       modules/claude-code.nix puts in home.packages, so that
#                       "is it installed" is an identity comparison rather than
#                       a search for a name.
#   homePackages     -- config.home.packages, for the same comparison.
#   winMergedFiles   -- every my.windowsBridge.files entry whose mode is
#                       "merge-json", as {name, target, text}. DERIVED from the
#                       option rather than enumerated here, which is the whole
#                       point of it: no-store-paths below used to scan
#                       winSettingsText alone, so it covered the one merged file
#                       that existed when it was written and would have covered
#                       the second one never. A merged file is exactly where a
#                       store path is unsurvivable, so the guard has to follow
#                       the mode, not a list somebody remembers to extend.
#   settingsText     -- the rendered WSL ~/.claude/settings.json, so a
#                       Windows-only choice can be shown NOT to reach it.
#   hookViaServiceText -- the text of the claude-hook-via-service.sh bridge
#                       file (empty if none is declared), for
#                       windows-bridge-hook-via-service-falls-back.
#   winProfileBins   -- every non-null windowsProfileBin the configuration
#                       declares, from BOTH the contributed hook commands and
#                       my.claudeCode.mcpServers, as a flat list of names.
{
  lib,
  pkgs,
  winSettingsText,
  winTargets,
  homeWriteGuard,
  homePackages,
  winMergedFiles,
  winProfileBins,
  hookViaServiceText,
  settingsText,
}: {
  windows-bridge-attribution =
    pkgs.runCommand "windows-bridge-attribution" {
      nativeBuildInputs = [pkgs.jq];
      settings = winSettingsText;
      passAsFile = ["settings"];
    } ''
      jq -e '.attribution == {commit: "", pr: ""}' "$settingsPath" >/dev/null \
        || { echo 'GUARD: the Windows settings.json fragment must set attribution to {commit: "", pr: ""}'; \
             echo '       Without it, commits and PRs made from a Windows Claude Code session'; \
             echo '       carry attribution trailers that the same work from WSL does not.'; exit 1; }
      touch $out
    '';

  # No /nix/store path may reach ANY merged Windows fragment.
  #
  # This is the invariant that makes generating the Windows side safe at all.
  # The WSL settings.json is rewritten from scratch on every switch, so a store
  # path in it is refreshed the moment it changes. A merged file is not:
  # activation writes the managed keys and leaves the file otherwise as it found
  # it, and nothing revisits it in between. A store path recorded there goes on
  # naming a generation that garbage collection is free to remove, and the
  # failure is silent -- the thing stops working on Windows while continuing to
  # work in WSL, which is the exact shape of drift this bridge exists to stop.
  #
  # Hence windowsProfileBin taking a NAME, rendered under windowsBinDir, instead
  # of a command. This guard is what keeps that from being merely a convention.
  #
  # SCOPED BY MODE, NOT BY NAME. It used to read winSettingsText and nothing
  # else, which was correct exactly as long as .claude/settings.json was the only
  # merged file -- and the .claude.json MCP fragment, added later, is a second
  # one built from the same windowsProfileBin machinery and carrying the same
  # hazard. Enumerating the files here would have meant the guard silently did
  # not cover it, and the way that omission announces itself is an MCP server
  # that stops starting on Windows some weeks after an unrelated garbage
  # collection. Following `mode == "merge-json"' means the next merged file is
  # covered on the day it is declared, by nobody remembering anything. Owned
  # files are deliberately out of scope: they are rewritten in full on every
  # switch, so a store path in one is refreshed exactly like the WSL settings.
  windows-bridge-no-store-paths =
    pkgs.runCommand "windows-bridge-no-store-paths" {
      nativeBuildInputs = [pkgs.jq];
      manifest = builtins.toJSON winMergedFiles;
      passAsFile = ["manifest"];
    } ''
      count=$(jq 'length' "$manifestPath")

      # A scan of nothing passes, and would go on passing after a refactor that
      # stopped this guard being handed any files at all. checks/dev-shell.nix
      # records what that costs: a guard that inspects the wrong thing is green
      # in exactly the way a guard that inspects the right thing is.
      if [ "$count" -eq 0 ]; then
        echo 'GUARD: no merge-json files were handed to this guard, so it scanned nothing.'
        echo '       modules/claude-code.nix contributes at least .claude/settings.json and'
        echo '       .claude.json unconditionally, so an empty set means winMergedFiles in'
        echo '       checks/default.nix stopped deriving them, not that the hazard is gone.'
        exit 1
      fi

      fail=0
      for i in $(seq 0 $((count - 1))); do
        name=$(jq -r ".[$i].name" "$manifestPath")
        target=$(jq -r ".[$i].target" "$manifestPath")
        jq -r ".[$i].text" "$manifestPath" > fragment.json
        if grep -o '/nix/store/[^"]*' fragment.json; then
          echo "GUARD: the Windows fragment '$name' ($target) names the /nix/store path(s) above."
          echo '       That file is merged, not regenerated, so the path is never refreshed:'
          echo '       it dangles as soon as the store path changes and the hook stops running,'
          echo '       silently, on the Windows side only.'
          echo '       Name the wrapper by windowsProfileBin instead; it is rendered through'
          echo '       windowsBinDir in modules/claude-code.nix.'
          fail=1
        fi
      done
      [ "$fail" -eq 0 ] || exit 1
      touch $out
    '';

  # No merged Windows fragment reaches a binary through ~/.nix-profile.
  #
  # The other half of the trade no-store-paths forces. A store path dangles
  # after a rebuild; ~/.nix-profile/bin is missing DURING one. home-manager's
  # installPackages runs `nix profile remove home-manager-path' and then a
  # separate `nix profile install' that evaluates for 8 to 46 seconds here, and
  # for that whole window the profile carries none of home.packages. Every
  # Windows hook that fired then died `zsh:1: no such file or directory', exit
  # 127. All eight such failures in the transcripts, 2026-10-25 to 2026-11-24,
  # fall inside one of those windows to the second -- seven of them the
  # home-root guard's PostToolUse:Bash, one its PreToolUse:Write -- and
  # kg-prompt-recall-hook was caught the same way once. A PreToolUse hook that
  # fails non-blockingly lets the write through, so for the length of a switch
  # the home-root rule was off on Windows.
  #
  # Scanned per merged file and by substring rather than by event, so an MCP
  # server in .claude.json is held to it exactly as a hook in settings.json is.
  # The positive half -- at least one crossing names windowsBinDir -- is there so
  # the guard cannot pass by scanning fragments that cross nothing at all.
  #
  # MUTATIONS, each a faithful edit of one anchor in modules/claude-code.nix,
  # restored from a pristine copy with its sha256 compared after every case:
  #
  #   MUTANT                                        no-nix-profile  home-guard-crosses
  #   windowsBinDir back to ~/.nix-profile/bin            1               1
  #   only the MCP renderer reverted                      1               0
  #   only the contributed-hook renderer reverted         1               0
  #   only the home-root guard command reverted           1               1
  #   windowsBinDir moved to ~/.local/bin (vacuity)       1               1
  #
  # Rows two and three are the reason this is scanned by file: home-guard-crosses
  # passes both, so without this guard a partial revert would ship. The first
  # run of the last row "failed" by aborting under errexit with no GUARD line
  # (see the `|| true' below); it is recorded here as re-run after that fix.
  windows-bridge-no-nix-profile =
    pkgs.runCommand "windows-bridge-no-nix-profile" {
      nativeBuildInputs = [pkgs.jq];
      manifest = builtins.toJSON winMergedFiles;
      passAsFile = ["manifest"];
    } ''
      count=$(jq 'length' "$manifestPath")
      if [ "$count" -eq 0 ]; then
        echo 'GUARD: no merge-json files were handed to this guard, so it scanned nothing.'
        exit 1
      fi

      fail=0
      crossings=0
      for i in $(seq 0 $((count - 1))); do
        name=$(jq -r ".[$i].name" "$manifestPath")
        target=$(jq -r ".[$i].target" "$manifestPath")
        jq -r ".[$i].text" "$manifestPath" > fragment.json
        if grep -o '[^"]*/\.nix-profile/[^"]*' fragment.json; then
          echo "GUARD: the Windows fragment '$name' ($target) reaches the binaries above"
          echo '       through ~/.nix-profile, which is missing for the 8-46 s of every'
          echo '       home-manager switch (nix profile remove, then a separate install).'
          echo '       A hook fired in that window exits 127; a PreToolUse guard that'
          echo '       fails that way lets the write through. Render it through'
          echo '       windowsBinDir in modules/claude-code.nix.'
          fail=1
        fi
        # `|| true' is load-bearing: stdenv runs this under errexit and
        # pipefail, so a fragment with no crossing in it made grep's exit 1
        # abort the whole builder with no GUARD line -- the vacuity mutant
        # "failed" for that reason before this was here, which is a check
        # failing without saying why, and would have failed a correct tree the
        # day a merged file that crosses nothing is added.
        n=$({ grep -o '/home-manager/gcroots/current-home/home-path/bin/' fragment.json || true; } | wc -l)
        crossings=$((crossings + n))
      done
      if [ "$crossings" -eq 0 ]; then
        echo 'GUARD: no merged fragment names a binary through windowsBinDir at all.'
        echo '       The home-root guard, the kg hooks and the MCP servers all cross, so'
        echo '       zero means the rendering changed shape and this guard is now'
        echo '       scanning text that crosses nothing.'
        fail=1
      fi
      [ "$fail" -eq 0 ] || exit 1
      touch $out
    '';

  # Every name crossed through home-path/bin is a name home.packages ships.
  #
  # windows-bridge-profile-bin-installed below asks the same question about one
  # package by identity, which is the stronger answer where it applies: it proves
  # THAT derivation is installed, not merely that something provides the name.
  # It cannot scale, because it has to be told which derivation to look for, and
  # there are now eight crossed names contributed by five modules: three hooks
  # and five MCP servers. (The home-root guard's crossing is deliberately not
  # among them. It is rendered directly by modules/claude-code.nix rather than
  # contributed to one of the hook lists, so it does not appear in the options
  # this reads -- and it does not need to, because the identity check below is
  # the stronger statement about exactly that binary.)
  #
  # So this one asks the weaker question of ALL of them, derived from the
  # options: build the profile home.packages would install, and require the file
  # to be there. Weaker because any package providing the name satisfies it;
  # sufficient because the failure being prevented is `command not found', and
  # the thing that reports it is a Windows-side MCP client that says only
  # "failed to connect". Both guards, not either: the identity check keeps the
  # one binary that matters most honest, and this one keeps the set complete.
  #
  # This is the statusline-command.sh failure with the arrow reversed, and it is
  # not hypothetical -- porkbun-mcp was NOT in home.packages when the MCP servers
  # were first made to cross. The WSL side registers it by store path and worked
  # throughout; the Windows entry named a profile path that did not exist. That
  # is the shape this refuses.
  windows-bridge-profile-bins-exist =
    pkgs.runCommand "windows-bridge-profile-bins-exist" {
      # The installed packages as store paths, one per line. `nix flake check'
      # cannot look at ~/.nix-profile -- that is a fact about a machine, not
      # about the flake -- but home.packages is the set activation installs
      # there, so asking it answers the same question ahead of time.
      #
      # NOT a symlinkJoin of them, which is the obvious way to write this and was
      # measured to be the wrong one: lndir over every package in home.packages
      # -- texlive, emacs, several node_modules trees -- had not finished after
      # 28 minutes on a fully warm store, and it would redo that work on any
      # change to home.packages, which is exactly when this guard needs to run.
      # Asking each package directly whether it carries bin/<name> answers the
      # identical question at the cost of one stat per package.
      #
      # Newline-TERMINATED rather than newline-separated, which is load-bearing
      # and cost a mutant to find. `while read' returns false at a final line
      # with no trailing newline: it assigns the variable and the loop body
      # never runs, so a separated list silently drops its LAST entry. The first
      # cut of this guard used concatStringsSep and passed a mutant that renamed
      # searxng's windowsProfileBin to a binary nothing installs -- because that
      # name sorted last. It checked seven of eight names and reported success,
      # which is the failure mode this whole file exists to refuse.
      pkgPaths =
        lib.concatMapStrings (d: "${d}\n")
        (lib.filter lib.isDerivation homePackages);
      bins = lib.concatMapStrings (n: "${n}\n") winProfileBins;
      passAsFile = ["pkgPaths" "bins"];
    } ''
      if [ ! -s "$binsPath" ]; then
        echo 'GUARD: nothing was handed to this guard as a crossed profile binary.'
        echo '       The knowledge-graph hooks and five MCP servers all name one, so an'
        echo '       empty list means winProfileBins in checks/default.nix stopped'
        echo '       deriving them and this check is inspecting nothing.'
        exit 1
      fi

      fail=0
      while read -r name; do
        [ -n "$name" ] || continue
        found=0
        while read -r pkg; do
          [ -n "$pkg" ] || continue
          if [ -e "$pkg/bin/$name" ]; then
            found=1
            break
          fi
        done < "$pkgPathsPath"
        if [ "$found" -eq 0 ]; then
          echo "GUARD: the Windows side is told to run home-path/bin/$name, but no"
          echo '       package in home.packages provides that name, so the path does not'
          echo '       exist. The WSL side keeps working -- it invokes the same program by'
          echo '       store path -- and the Windows half fails with "command not found",'
          echo '       or, for an MCP server, with nothing but "failed to connect".'
          echo '       Add the package that provides it to home.packages, or set that'
          echo '       windowsProfileBin to null if it was never meant to cross.'
          fail=1
        fi
      done < "$binsPath"
      [ "$fail" -eq 0 ] || exit 1
      touch $out
    '';

  # The knowledge-graph hooks reach Windows FROM THE FLAKE.
  #
  # Before this, C:\Users\<winuser>\.claude\settings.json carried three
  # hand-written hook entries -- kg-session-start-hook, kg-prompt-recall-hook and
  # kg-capture-hook-win -- that appeared nowhere in this repository. The WSL half
  # got its hooks from modules/claude-kg; the Windows half got them from whoever
  # last edited that file. Rebuilding the WSL instance reproduced one half and
  # not the other, and nothing anywhere said so.
  #
  # kg-capture-hook-win is the sharpest case: modules/claude-kg builds it purely
  # for the Windows caller, so its only consumer in the world was that
  # hand-written line -- a package the flake built for a reference the flake could
  # not see. Asserting all three keeps the generated fragment from quietly losing
  # them the way the attribution block was lost.
  windows-bridge-claude-kg-hooks =
    pkgs.runCommand "windows-bridge-claude-kg-hooks" {
      nativeBuildInputs = [pkgs.jq];
      settings = winSettingsText;
      passAsFile = ["settings"];
    } ''
      for want in \
        SessionStart:kg-session-start-hook \
        UserPromptSubmit:kg-prompt-recall-hook \
        SessionEnd:kg-capture-hook-win; do
        event=''${want%%:*}
        bin=''${want##*:}
        jq -e --arg e "$event" --arg b "$bin" \
          '[.hooks[$e][]?.hooks[]?.command] | any(test("/" + $b + "( |$)"))' \
          "$settingsPath" > /dev/null \
          || { echo "GUARD: the Windows settings.json fragment runs no $bin on $event."; \
               echo '       Those three hooks lived only in the Windows file, by hand, until'; \
               echo '       they were generated here. Dropping one means a rebuilt machine'; \
               echo '       runs the knowledge graph on the WSL side only, and says nothing.'; \
               exit 1; }
      done

      # The prompt hook asks kg-recall-service with curl.exe first and keeps
      # the wsl.exe crossing as its fallback (2026-12-01). Both halves must be
      # on the command line: without the wrapper every prompt pays the ~0.8s
      # crossing and a fresh Python again; without the crossing a Windows
      # prompt gets no recall at all whenever the service is not up. The
      # wrapper's behaviour is windows-bridge-hook-via-service-falls-back.
      jq -e '[.hooks.UserPromptSubmit[]?.hooks[]?.command
              | select(test("/kg-prompt-recall-hook( |$)"))]
             | any(startswith("bash ~/.claude/claude-hook-via-service.sh ")
                   and test(" wsl[.]exe -d [^ ]+ -- [^ ]*/home-manager/gcroots/current-home/home-path/bin/kg-prompt-recall-hook( |$)"))' \
        "$settingsPath" > /dev/null \
        || { echo 'GUARD: the Windows UserPromptSubmit kg hook is not "curl.exe to kg-recall-service,'; \
             echo '       falling back to wsl.exe ... kg-prompt-recall-hook". It must name both the'; \
             echo '       claude-hook-via-service.sh wrapper and the crossing it falls back to.'; \
             exit 1; }
      touch $out
    '';

  # The Windows prompt hook's wrapper does what its command line promises.
  #
  # windows-bridge-claude-kg-hooks reads the command; this RUNS it -- the exact
  # string from the fragment, through bash, with the wrapper as the bridge
  # writes it into ~/.claude -- against a stand-in service, with curl.exe the
  # real curl and wsl.exe a recorder. Each branch of hookViaServiceScript
  # (modules/claude-code.nix) is a case: what is printed where, the exit code,
  # whether it crossed, and that a crossing receives the payload on stdin byte
  # for byte (a fallback that dropped stdin would run the hook on nothing, exit
  # 0, and look exactly like "nothing relevant").
  #
  # MUTATION MATRIX, 2026-12-01. One anchor per mutant in a pristine copy of
  # modules/claude-code.nix or modules/claude-kg/default.nix, the named guard
  # built alone, exit code read, file restored and sha256 compared (all
  # matched). Control: this guard and windows-bridge-claude-kg-hooks PASS (0).
  #
  #   MUTANT                                     CAUGHT BY
  #   kg hook loses windowsService               claude-kg-hooks (1), this (1)
  #   command loses the wsl.exe fallback         claude-kg-hooks (1)
  #   wrapper never falls back                   this: down, no crossing (1)
  #   fallback drops stdin (</dev/null)          this: payload not intact (1)
  #   wrapper crosses on 503                     this: 503 exited 0 (1)
  #   MSYS_NO_PATHCONV not exported              this: env unset (1)
  #   crosses after accepted-then-silent         this: hang exited 0 (1)
  windows-bridge-hook-via-service-falls-back =
    pkgs.runCommand "windows-bridge-hook-via-service-falls-back" {
      nativeBuildInputs = [pkgs.jq pkgs.curl pkgs.python3 pkgs.bash pkgs.coreutils pkgs.diffutils];
      settings = winSettingsText;
      wrapper = hookViaServiceText;
      passAsFile = ["settings" "wrapper"];
    } ''
      fail() { echo "GUARD: $1"; shift; for l in "$@"; do echo "       $l"; done; exit 1; }

      cmd=$(jq -r '[.hooks.UserPromptSubmit[]?.hooks[]?.command | select(test("/kg-prompt-recall-hook( |$)"))][0] // ""' "$settingsPath")
      [ -n "$cmd" ] || fail 'the Windows fragment has no UserPromptSubmit kg-prompt-recall-hook command.'
      [ -s "$wrapperPath" ] || fail 'no claude-hook-via-service.sh bridge file is declared for the command to run.'
      url=$(printf '%s' "$cmd" | grep -oE 'http://127[.]0[.]0[.]1:[0-9]+/[a-z]+' | head -1 || true)
      [ -n "$url" ] || fail "the command names no loopback service URL: $cmd"
      port=''${url#http://127.0.0.1:}
      port=''${port%%/*}

      export HOME="$TMPDIR/winhome"
      mkdir -p "$HOME/.claude" stub
      cp "$wrapperPath" "$HOME/.claude/claude-hook-via-service.sh"
      ln -s "$(command -v curl)" stub/curl.exe
      cat > stub/wsl.exe <<'SH'
      #!/bin/sh
      printf '%s\n' "$@" > "$TMPDIR/wsl.argv"
      printf '%s' "''${MSYS_NO_PATHCONV:-unset}" > "$TMPDIR/wsl.env"
      cat > "$TMPDIR/wsl.stdin"
      echo 'FALLBACK OUT'
      SH
      chmod +x stub/wsl.exe
      export PATH="$PWD/stub:$PATH"

      cat > svc.py <<'PY'
      import http.server, sys, time
      MODE, BODY = sys.argv[2], sys.argv[3]
      class H(http.server.BaseHTTPRequestHandler):
          def log_message(self, *a): pass
          def do_POST(self):
              raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
              open(BODY, "wb").write(raw)
              mode = open(MODE).read().strip()
              if mode == "hang":
                  time.sleep(60)
                  return
              code = int(mode)
              out = {200: b"OUT-200\n", 503: b"ERR-503\n"}.get(code, b"broken\n")
              self.send_response(code)
              self.send_header("Content-Length", str(len(out)))
              self.end_headers()
              self.wfile.write(out)
      s = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H)
      s.daemon_threads = True
      s.serve_forever()
      PY
      echo 200 > mode
      python3 svc.py "$port" mode "$TMPDIR/svc.body" </dev/null >svc.log 2>&1 &
      svc=$!
      trap 'kill $svc 2>/dev/null || true' EXIT
      up=0
      for _ in $(seq 1 100); do
        if curl -s -o /dev/null --max-time 1 -X POST "$url" -d '{}'; then up=1; break; fi
        sleep 0.1
      done
      [ "$up" -eq 1 ] || fail 'the stand-in service never came up.' "$(cat svc.log)"

      payload='{"prompt":"what about C:\\Users\\x -- ünïcode \"q\"","session_id":"s"}'
      # Plus the one newline the wrapper's here-strings append (it reads and
      # forwards stdin without forking; see hookViaServiceScript). Nothing
      # else may differ.
      printf '%s\n' "$payload" > want.stdin
      # hook NAME -> rc, ms; stdout in o, stderr in e; crossing in wsl.*
      hook() {
        rm -f "$TMPDIR"/wsl.* "$TMPDIR/svc.body" o e
        local s
        s=$(date +%s%3N)
        rc=0
        printf '%s' "$payload" | bash -c "$cmd" >o 2>e || rc=$?
        ms=$(( $(date +%s%3N) - s ))
        echo "  $1: rc=$rc in ''${ms}ms"
      }

      echo 200 > mode
      hook 'service 200'
      [ "$rc" -eq 0 ] || fail "200: exited $rc; want 0." "$(cat e)"
      printf 'OUT-200\n' > want.out
      cmp -s want.out o || fail '200: stdout is not the service body byte for byte.' "$(cat o)"
      [ ! -e "$TMPDIR/wsl.argv" ] || fail '200: crossed to wsl.exe although the service answered.'
      cmp -s want.stdin "$TMPDIR/svc.body" || fail '200: the service did not receive the payload intact.'

      echo 503 > mode
      hook 'service 503'
      [ "$rc" -eq 1 ] || fail "503: exited $rc; want 1 (reported, never 2)."
      if [ "$(cat e)" != 'ERR-503' ] || [ -s o ]; then
        fail '503: the body must go to stderr and nothing to stdout.'
      fi
      [ ! -e "$TMPDIR/wsl.argv" ] || fail '503: crossed to wsl.exe although the service had answered.'

      echo 500 > mode
      hook 'service 500'
      if [ "$rc" -ne 1 ] || ! grep -q 'HTTP 500' e; then
        fail "500: exited $rc without naming the status." "$(cat e)"
      fi
      [ ! -e "$TMPDIR/wsl.argv" ] || fail '500: crossed to wsl.exe although the service had answered.'

      echo hang > mode
      hook 'service accepts, never answers'
      [ "$rc" -eq 1 ] || fail "hang: exited $rc; want 1."
      [ ! -e "$TMPDIR/wsl.argv" ] || fail 'hang: crossed after the service accepted; the hook timeout has no room for it.'
      [ "$ms" -le 9000 ] || fail "hang: took ''${ms}ms; curl's --max-time must bound it."

      kill $svc 2>/dev/null || true
      wait $svc 2>/dev/null || true
      hook 'nothing listening'
      [ -e "$TMPDIR/wsl.argv" ] || fail 'down: did NOT cross to wsl.exe with nothing listening.' \
        'A Windows prompt would get no recall whenever the service is not up.'
      cmp -s want.stdin "$TMPDIR/wsl.stdin" || fail 'down: the crossing did not receive the payload on stdin intact.' \
        "got: $(cat "$TMPDIR/wsl.stdin")"
      if [ "$rc" -ne 0 ] || [ "$(cat o)" != 'FALLBACK OUT' ]; then
        fail "down: the crossing's stdout and exit code were not passed through (rc=$rc)."
      fi
      if ! grep -qx -- '--' "$TMPDIR/wsl.argv" || ! grep -q '/kg-prompt-recall-hook$' "$TMPDIR/wsl.argv"; then
        fail 'down: wsl.exe was not given the crossing from the command line.' "$(cat "$TMPDIR/wsl.argv")"
      fi
      [ "$(cat "$TMPDIR/wsl.env")" = 1 ] || fail 'down: MSYS_NO_PATHCONV was not set for wsl.exe; Git Bash would mangle the /home path.'
      [ "$ms" -le 4000 ] || fail "down: took ''${ms}ms before crossing; the connect timeout must keep this short."

      touch $out
    '';

  # The Windows-only Claude Code choices are claimed by the fragments.
  #
  # Made by hand in the Windows files on 2026-12-01 and then moved here, so a
  # rebuilt machine gets them from the flake: two plugins switched off, the
  # cloudflare-api MCP server's 24 skills switched off under BOTH of the
  # prefixes Claude Code keys them by, that server itself in .claude.json, and
  # autoUpdates for the native install. Each is a key the merge claims and
  # nothing else checks: drop one from modules/claude-code.nix and every other
  # guard stays green while the Windows file quietly keeps whatever it had --
  # until it is rebuilt, when the choice is simply gone.
  #
  # The other direction too: none of it may reach the WSL settings.json, where
  # the binary is the store's and nobody chose any of it.
  #
  # MUTATION MATRIX, 2026-12-01 (one anchor in a pristine modules/claude-code.nix,
  # this guard built alone, file restored and sha256 compared; all matched).
  # Control PASSES (0); every mutant fails with its GUARD: line (1):
  #   Windows-only plugins dropped from the fragment
  #   skillOverrides rendered under one prefix only
  #   one skill ("wrangler") dropped from the list
  #   cloudflare-api server renamed away
  #   autoUpdates dropped
  #   Windows-only plugins leaking into the WSL settings.json
  windows-bridge-windows-choices =
    pkgs.runCommand "windows-bridge-windows-choices" {
      nativeBuildInputs = [pkgs.jq];
      settings = winSettingsText;
      wsl = settingsText;
      manifest = builtins.toJSON winMergedFiles;
      passAsFile = ["settings" "wsl" "manifest"];
    } ''
      fail() { echo "GUARD: $1"; shift; for l in "$@"; do echo "       $l"; done; exit 1; }

      jq -r '.[] | select(.target == ".claude.json") | .text' "$manifestPath" > claude.json
      [ -s claude.json ] || fail 'no merged .claude.json fragment was handed to this guard.'

      jq -e '.enabledPlugins["cloudflare@cloudflare"] == false
             and .enabledPlugins["cowork-plugin-management@synced"] == false' "$settingsPath" >/dev/null \
        || fail 'the Windows settings.json fragment no longer switches off cloudflare@cloudflare and cowork-plugin-management@synced.'

      # 24 skills x 2 prefixes, every one "off", and both prefixes for every
      # name: a list rendered under one prefix only would leave half on.
      jq -e '.skillOverrides as $o
             | ($o | length) == 48
             and ($o | to_entries | all(.value == "off"))
             and ([$o | keys[] | select(startswith("cloudflare-api:")) | ltrimstr("cloudflare-api:")] | sort)
                 == ([$o | keys[] | select(startswith("plugin_cloudflare_cloudflare-api:")) | ltrimstr("plugin_cloudflare_cloudflare-api:")] | sort)
             and ($o | has("cloudflare-api:wrangler") and has("plugin_cloudflare_cloudflare-api:agents-sdk"))' \
        "$settingsPath" >/dev/null \
        || fail 'skillOverrides is not the 24 cloudflare-api skills "off" under both prefixes.' \
          "got: $(jq -c '.skillOverrides | keys' "$settingsPath")"

      jq -e '.mcpServers["cloudflare-api"] == {type: "http", url: "https://mcp.cloudflare.com/mcp"}' claude.json >/dev/null \
        || fail '.claude.json no longer registers cloudflare-api as the bare http server (OAuth, no headers).' \
          "got: $(jq -c '.mcpServers["cloudflare-api"]' claude.json)"
      jq -e '.autoUpdates == true' claude.json >/dev/null \
        || fail '.claude.json no longer sets autoUpdates: the native Windows install would stop updating itself.'

      jq -e '(((.enabledPlugins // {}) | has("cloudflare@cloudflare") or has("cowork-plugin-management@synced")) | not)
             and (has("skillOverrides") | not)' "$wslPath" >/dev/null \
        || fail 'a Windows-only choice reached the WSL settings.json.'
      touch $out
    '';

  # THE MUTATION MATRIX FOR THE TWO GUARDS BELOW, and for the two they lean on.
  # Eight cases, eight caught, none missed, and every case restored from a
  # pristine copy rather than with git, so the worktree's index was never
  # touched. The restore is a step with its own evidence -- a sha256 over all
  # four files, compared before and after each case -- because "restore" written
  # as a trailing clause is how a mutation gets left in a worktree for somebody
  # else to find and read as real config.
  #
  #   claude-home-guard-decides
  #     the separator conversion written unquoted again
  #     is_home_root forgetting the Windows profile shape
  #     the UNC case removed
  #     is_home_root refusing everything          <- the allow rows, in reverse
  #   windows-bridge-home-guard-crosses
  #     PreToolUse ceasing to cross
  #     PostToolUse ceasing to cross
  #   windows-bridge-no-store-paths
  #     the crossing named by store path instead of through the profile
  #   windows-bridge-profile-bin-installed
  #     the guard dropped from home.packages
  #
  #
  # The fourth case is the one worth keeping. A matrix of refusals can be
  # satisfied by a guard that refuses everything, and would then be green while
  # blocking every write this configuration makes. Testing only the direction
  # you are afraid of is how a forbid-only check comes to pass vacuously.
  #
  # SIX MORE when the MCP servers were made to cross, and this round did NOT go
  # six for six the first time. Run 1 passed two mutants it had to catch, and
  # both were defects in the new work rather than in the mutants. They are
  # written out here because each is a way of writing this that looks right:
  #
  #   RUN 1, case (c). `windowsProfileBin' was declared as nullOr str with no
  #   `default', on the belief -- stated at length in its own description -- that
  #   the missing default was the guard. It is not. lib/types.nix gives nullOr
  #   `emptyValue = { value = null; }', and lib/modules.nix:1261 uses a type's
  #   emptyValue in place of the "used but not defined" error. Deleting the line
  #   from modules/emacs-mcp.nix therefore evaluated cleanly, defaulted to null,
  #   and dropped the emacs server out of the Windows fragment in silence: the
  #   exact failure the option was added to prevent, delivered by the option
  #   added to prevent it. Fixed by stripping emptyValue from the type.
  #
  #   RUN 1, case (b). This file's own profile-bins-exist built its two lists
  #   with concatStringsSep, so neither ended in a newline, and `while read'
  #   does not run the body for a final unterminated line. It checked seven of
  #   the eight crossed names and reported success. The mutant it passed renamed
  #   searxng's windowsProfileBin -- which sorts LAST. Fixed by terminating each
  #   line instead of separating them.
  #
  # Both were found by running the matrix, neither by reading the code, and the
  # second was a guard that had already been observed passing on a correct tree.
  # That is the whole argument for this file's insistence on showing a check
  # fail: a green guard and a guard that works are different claims.
  #
  # RUN 2, after those fixes -- six cases, six correct, none missed:
  #
  #   a store path in the .claude.json MCP fragment   no-store-paths       (1)
  #   windowsProfileBin naming a missing binary,
  #     the name sorting LAST (run 1's escapee)       profile-bins-exist   (1)
  #   the same, a name NOT sorting last               profile-bins-exist   (1)
  #   a server declaring no windowsProfileBin at all  evaluation           (1)
  #   a non-stdio server that still asks to cross     evaluation           (1)
  #   a server opting out with null                   nothing: PASSES      (0)
  #
  # The two rows either side of last are deliberate pairs. Mutating a name that
  # does not sort last is what distinguishes "the guard reads its list" from
  # "the guard reads all of its list", which is the bug run 1 had. And the final
  # row is the same shape as the fourth case above, kept for the same reason: a
  # required windowsProfileBin whose null case did not work would leave no way
  # to declare a deliberately WSL-only server except by defeating the check. It
  # has to be possible to say no; what is refused is saying nothing.
  #
  # To re-run: mutate one anchor, build that check, expect a non-zero exit, put
  # the file back, and confirm the digest matches before moving on.

  # The binary a Windows hook names is one the flake actually installs.
  #
  # windows-bridge-no-store-paths forces every crossed command to be named
  # through the active generation's home-path/bin, because a store path in a
  # merged file dangles. That trade is only sound if home-path really carries the
  # name: a hook pointing at home-path/bin/claude-home-guard when nothing puts
  # claude-home-guard in home.packages is not a dangling path, it is a command not
  # found -- which Claude Code reports, if at all, on the Windows side only.
  #
  # This is the statusline-command.sh failure with the arrow reversed. There the
  # settings key named a script the flake did not install; here the settings key
  # names a BINARY the flake might not install, and the WSL side would go on
  # working throughout because it invokes the same program by store path.
  #
  # Compared by identity at eval time rather than by looking for a file: asking
  # whether this exact derivation is in home.packages is a question with an
  # exact answer, where searching a built profile for a name would pass on any
  # other package that happened to provide one.
  windows-bridge-profile-bin-installed =
    pkgs.runCommand "windows-bridge-profile-bin-installed" {
      installed = lib.boolToString (lib.elem homeWriteGuard homePackages);
      guard = homeWriteGuard.name;
    } ''
      if [ "$installed" != "true" ]; then
        echo "GUARD: $guard is named in the Windows settings.json fragment through"
        echo '       home-path/bin, but it is not in home.packages, so that path'
        echo '       does not exist. The WSL side keeps working -- it calls the same'
        echo '       program by store path -- and the Windows hook silently stops.'
        echo '       Add it to home.packages in modules/claude-code.nix.'
        exit 1
      fi
      touch $out
    '';

  # The home-root write rule is enforced on BOTH sides of the boundary.
  #
  # checks/claude-home-guard.nix proves the hook decides correctly, including on
  # the backslash and drive-letter paths only the Windows caller produces. It
  # cannot prove the Windows caller ever reaches it. That is this guard, and the
  # two together are the whole claim: the rule is right, and it runs.
  #
  # The failure this prevents is not a wrong decision but a missing one, and it
  # is invisible from the WSL side by construction -- `hms' would go on
  # installing the WSL hook, `nix flake check' would go on passing, and the only
  # symptom would be scratch files accumulating in C:\Users\<winuser>, which is
  # a directory nobody lists. That is precisely how 371 of them accumulated in
  # /home/gfoster.
  #
  # Asserted through windowsBinDir (the active generation's home-path/bin)
  # rather than by store path, which windows-bridge-no-store-paths independently
  # forbids, and rather than through ~/.nix-profile/bin, which
  # windows-bridge-no-nix-profile forbids: between them, the command has to be a
  # generation name AND has to be this name.
  windows-bridge-home-guard-crosses =
    pkgs.runCommand "windows-bridge-home-guard-crosses" {
      nativeBuildInputs = [pkgs.jq];
      settings = winSettingsText;
      passAsFile = ["settings"];
    } ''
      for want in \
        PreToolUse:claude-home-guard \
        PostToolUse:"claude-home-guard detect"; do
        event=''${want%%:*}
        bin=''${want#*:}
        jq -e --arg e "$event" --arg b "$bin" \
          '[.hooks[$e][]?.hooks[]?.command] | any(endswith("/home-manager/gcroots/current-home/home-path/bin/" + $b))' \
          "$settingsPath" > /dev/null \
          || { echo "GUARD: the Windows settings.json fragment runs no $bin on $event."; \
               echo '       The home-root write rule would then be enforced on the WSL side'; \
               echo '       only, while the Windows side went on writing scratch into'; \
               echo '       C:\Users\<winuser> with nothing to notice. See homeWriteGuard.'; \
               exit 1; }
      done
      touch $out
    '';

  # Each managed Claude surface still crosses to Windows AT ALL.
  #
  # The other guards in this file check that what crosses is correct. This one
  # checks that it crosses, which is the failure that actually happened: the
  # Windows skills, subagents and CLAUDE.md were not wrong so much as unclaimed,
  # copied by hand in August and never revisited, and no check could have noticed
  # because no check knew they were supposed to exist. `nix flake check' cannot
  # read C:\Users, so this asserts against the set of targets the flake claims --
  # the closest thing to that file tree that is knowable at eval time.
  #
  # Deliberately a presence test and not a content test. Content is already
  # settled: both sides read the same bundle in modules/claude-skills and the
  # same claudeMdSections join, so a guard comparing them would compare a value
  # to itself and could only ever pass. What is genuinely losable is the
  # CONTRIBUTION -- a refactor that drops `my.windowsBridge.files' from a module
  # leaves every other check green and silently returns the Windows side to being
  # maintained by hand.
  windows-bridge-claude-surfaces =
    pkgs.runCommand "windows-bridge-claude-surfaces" {
      targets = lib.concatStringsSep "\n" winTargets;
      passAsFile = ["targets"];
    } ''
      need() {
        grep -qE "$1" "$targetsPath" && return 0
        echo "GUARD: no Windows-side target matches $1"
        echo "       $2"
        echo '       Claude Code runs natively on Windows here and reads that path.'
        echo '       Dropping the bridge entry does not break anything visibly; it'
        echo '       just returns the file to being maintained by hand, which is how'
        echo '       the stale skills and the missing attribution block happened.'
        exit 1
      }
      need '^\.claude/CLAUDE\.md$' 'The user-scope directives, including the knowledge-graph write-side directive.'
      need '^\.claude/statusline-command\.sh$' 'The statusline named by the settings fragment; without it the key points at nothing.'
      need '^\.claude/skills/' 'The skill bundle from modules/claude-skills.'
      need '^\.claude/agents/' 'The subagent definitions from modules/claude-skills.'
      touch $out
    '';
}
