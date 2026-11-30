# Guards on what `home-manager switch' does to user units that are RUNNING.
#
# The failure this encodes, measured on 2026-11-30 and not assumed. `hms' died
# with "Error switching systemd units ... timed out waiting on channel", so
# activation stopped after reloadSystemd and every later step --
# scottappAgents, searxngSettings, windowsBridge and the current-home GC
# root -- never ran. The journal said why. bench-refresh.timer had started a
# run at 16:35:59; the switch changed the unit; sd-switch (0.6.4) stopped and
# restarted the ACTIVE oneshot at 16:37:20 and then waited for its start job,
# which for a oneshot is the whole run. It finished at 16:39:34: 134s, past
# sd-switch's default 120000ms --timeout. ollama (20s with its warm-up) and
# ollama-models (63s) were inside the budget and were not the cause.
#
# The general rule: a oneshot that a TIMER starts can be mid-run at any moment
# a switch happens, and whether it is long is a fact about that night's data,
# not about the unit -- kg-snapshot took 6m45s every night for a week and then
# 12s. `X-SwitchMethod=keep-old' makes sd-switch leave a running instance
# alone; it finishes on the old ExecStart and the next tick uses the new unit.
#
# WHAT IS READ. The generated unit FILES, as activation would link them into
# ~/.config/systemd/user -- the `source' of every `systemd/user/<name>.service'
# and `.timer' entry home-manager puts in xdg.configFile -- not the
# systemd.user.services attrset. A key set in the attrset that home-manager
# filtered out of the file (it drops null and empty values) is a key sd-switch
# never sees, so the file is the only honest place to look.
#
# Timers are DISCOVERED, not listed, so a timer-driven oneshot added later is
# covered the day it appears. The target is the timer's [Timer] Unit= when it
# sets one and the same-named .service otherwise, as systemd resolves it.
#
# Deliberately NOT covered: ollama-models. It is a oneshot, but nothing times
# it; it is ordered after ollama and has to restart WITH ollama on a switch,
# which is exactly what keep-old would stop. A timer-less oneshot is outside
# this guard by construction, not by an exemption list.
#
# NOTE for anyone editing this builder: stdenv runs it under
# `set -eu -o pipefail'; every lookup that may legitimately find nothing goes
# through awk, which exits 0 on no match (see checks/ollama.nix).
#
# MUTATION MATRIX, 2026-11-30. Each mutant edited one line of a pristine
# module, this guard was built alone and its exit code read, and the file was
# restored and its sha256 compared before the next case:
#
#   MUTANT                                              RESULT (exit)
#   none (control)                                      PASS (0)
#   bench-refresh X-SwitchMethod line removed           GUARD: bench-refresh
#                                                       ... '' (1)
#   bench-refresh X-SwitchMethod = "restart"            GUARD: bench-refresh
#                                                       ... 'restart' (1)
#   kg-snapshot X-SwitchMethod line removed             GUARD: kg-snapshot
#                                                       ... '' (1)
#   bench-refresh keep-old moved to [Service]           GUARD: bench-refresh
#     (Service."X-SwitchMethod" -- sd-switch reads      ... '' (1)
#     only [Unit], so a grep for the key would pass)
#
# Inputs, passed by checks/default.nix. Nothing in this file reads flake.nix's
# scope; if it is not in this list, it is not available here.
#   lib       -- nixpkgs.lib.
#   pkgs      -- `pkgsFor system` for the system being checked.
#   unitFiles -- attrset of "<name>.service" / "<name>.timer" -> the generated
#                unit file's store path, from the BUILT home configuration.
#
# Paths are relative to THIS file, so anything at the repo root reads `../`.
{
  lib,
  pkgs,
  unitFiles,
}: let
  # One directory holding every generated unit under its real file name, which
  # is how sd-switch and systemd see them.
  unitDir =
    pkgs.linkFarm "user-units"
    (lib.mapAttrsToList (name: path: {inherit name path;}) unitFiles);
in {
  timer-oneshots-keep-old-on-switch =
    pkgs.runCommand "timer-oneshots-keep-old-on-switch" {
      inherit unitDir;
    } ''
      # The last value of KEY in [SECTION], as systemd reads a single-valued
      # key. Prints nothing when it is absent.
      ini_get() {
        awk -v want="$2" -v key="$3" '
          /^[[:space:]]*\[/ { sec = $0; gsub(/^[[:space:]]*\[|\][[:space:]]*$/, "", sec); next }
          sec == want {
            line = $0
            if (match(line, "^[[:space:]]*" key "[[:space:]]*=")) {
              v = substr(line, RLENGTH + 1)
              gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
            }
          }
          END { print v }
        ' "$1"
      }

      fail=0
      timers=0
      oneshots=0
      for timer in "$unitDir"/*.timer; do
        [ -e "$timer" ] || continue
        timers=$((timers + 1))
        tname=$(basename "$timer")
        target=$(ini_get "$timer" Timer Unit)
        [ -n "$target" ] || target="''${tname%.timer}.service"
        case "$target" in
          *.service) ;;
          *) continue ;;
        esac
        svc="$unitDir/$target"
        if [ ! -e "$svc" ]; then
          echo "GUARD: $tname starts $target, which this configuration does not generate;"
          echo '       the guard cannot vouch for how a switch treats it.'
          fail=1
          continue
        fi
        [ "$(ini_get "$svc" Service Type)" = oneshot ] || continue
        oneshots=$((oneshots + 1))
        method=$(ini_get "$svc" Unit X-SwitchMethod)
        if [ "$method" != keep-old ]; then
          echo "GUARD: $target is a Type=oneshot started by $tname, and its [Unit]"
          echo "       X-SwitchMethod is '$method', not 'keep-old'."
          echo '       sd-switch restarts an active oneshot whose unit changed and waits'
          echo '       for the run against a 120s timeout; on 2026-11-30 bench-refresh'
          echo '       ran 134s and `hms` aborted mid-activation. Set'
          echo '       Unit."X-SwitchMethod" = "keep-old" on the service.'
          fail=1
        fi
      done
      if [ "$timers" -eq 0 ]; then
        echo 'GUARD: found no generated .timer units at all; bench-refresh and kg-snapshot'
        echo '       both have one, so the unit files moved and this guard checked nothing.'
        fail=1
      fi
      [ "$fail" -eq 0 ] || exit 1
      echo "timer-oneshots-keep-old-on-switch: $timers timer(s), $oneshots oneshot target(s), all keep-old"
      touch $out
    '';
}
