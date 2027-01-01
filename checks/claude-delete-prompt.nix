# Guard: Claude Code always asks before it deletes, on both sides of the WSL
# boundary.
#
# WHAT HAPPENED. On 2026-12-31 an agent deleted files it had only been asked
# about. modules/claude-code.nix now carries `deletePromptRules', a list of
# `permissions.ask' rules covering the ordinary delete commands of both shells,
# rendered into the WSL ~/.claude/settings.json and into the managed fragment
# modules/windows-bridge.nix merges into C:\Users\<winuser>\.claude\settings.json.
#
# WHY IT NEEDS A GUARD. Every way this rule can stop working is silent. Nothing
# errors when an `ask' rule goes missing; the delete just runs. And the Windows
# file is the one checks/claude-settings.nix has never been able to see, which
# is the exact gap windows-bridge-attribution was written for. So this reads
# BOTH renderings.
#
# THE LIST IS REPEATED HERE ON PURPOSE rather than read from the module. A guard
# that compared the output with the module's own list would pass when a rule was
# deleted from that list, which is the regression. Adding a rule to the module
# needs no change here (the assertion is "contains at least these"); removing
# one fails until it is removed here as well, which makes it a decision.
#
# Inputs, passed by checks/default.nix. Nothing in this file reads flake.nix's
# scope; if it is not in this list, it is not available here.
#   pkgs             -- `pkgsFor system` for the system being checked.
#   settingsText     -- the RENDERED text of the WSL ~/.claude/settings.json
#                       (config.home.file.".claude/settings.json".text).
#   winSettingsText  -- the RENDERED managed fragment for the Windows
#                       .claude/settings.json
#                       (config.my.windowsBridge.files.claude-settings.text).
#
# SHOWN FAILING (see checks/windows-bridge.nix for why that is recorded). Each
# was broken on purpose in modules/claude-code.nix, this guard built alone, and
# its exit code read; all four were caught:
#
#   MUTATION                                                       EXIT
#   "Bash(rm *)" removed from deletePromptRules                    1
#   `permissions' dropped from windowsSettings                     1
#   "Bash(rm -rf *)" added to settings.permissions.allow           1
#   windowsSettings.permissions given an `allow' list as well      1
#
# Re-run one by editing the module, then:
#   nix build .#checks.x86_64-linux.claude-delete-prompt --no-link; echo $?
{
  pkgs,
  settingsText,
  winSettingsText,
}: {
  claude-delete-prompt =
    pkgs.runCommand "claude-delete-prompt" {
      nativeBuildInputs = [pkgs.jq];
      settings = settingsText;
      winSettings = winSettingsText;
      required = builtins.toJSON [
        "Bash(rm *)"
        "Bash(rmdir *)"
        "Bash(unlink *)"
        "Bash(shred *)"
        "Bash(find * -delete*)"
        "Bash(find * -exec rm *)"
        "Bash(git clean *)"
        "PowerShell(Remove-Item *)"
        "PowerShell(rm *)"
        "PowerShell(del *)"
        "PowerShell(rd *)"
        "PowerShell(ri *)"
        "PowerShell(erase *)"
        "PowerShell(rmdir *)"
        "PowerShell(Clear-Content *)"
        "PowerShell(Clear-RecycleBin*)"
      ];
      passAsFile = ["settings" "winSettings" "required"];
    } ''
      fail=0

      check() {
        local label="$1" file="$2" missing shadow

        # 1. Every delete-prompt rule is in permissions.ask.
        missing=$(jq -r --slurpfile r "$requiredPath" \
          '$r[0] - (.permissions.ask // []) | .[]' "$file")
        if [ -n "$missing" ]; then
          echo "GUARD: $label is missing these permissions.ask rules, so the"
          echo "       matching delete commands would run without a prompt:"
          echo "$missing" | sed 's/^/         /'
          fail=1
        fi

        # 2. Nothing auto-allows a delete. `ask' outranks `allow' today, but an
        #    allow rule for rm is a standing statement that deletes are fine,
        #    one precedence change or one dropped ask rule away from being true.
        #    Both rule spellings are covered: `Bash(rm *)' and the older
        #    `Bash(rm:*)'.
        shadow=$(jq -r '(.permissions.allow // [])[]
          | select(test("^(Bash\\(rm|PowerShell\\(Remove-Item)([ :)]|$)"))' "$file")
        if [ -n "$shadow" ]; then
          echo "GUARD: $label auto-allows a delete command in permissions.allow:"
          echo "$shadow" | sed 's/^/         /'
          echo "       Deletes must always prompt. Remove the allow rule."
          fail=1
        fi
      }

      check "the WSL settings.json" "$settingsPath"
      check "the Windows settings.json fragment" "$winSettingsPath"

      # 3. The Windows fragment claims permissions.ask and NOTHING ELSE under
      #    permissions. The bridge merges with jq's `*', which replaces arrays:
      #    a claimed `allow' would delete every rule approved on that machine
      #    with "always allow" since the last switch, on every switch.
      jq -e '(.permissions | keys) == ["ask"]' "$winSettingsPath" >/dev/null || {
        echo 'GUARD: the Windows settings.json fragment must claim exactly'
        echo '       permissions.ask and no other key under permissions; it claims:'
        jq -c '.permissions | keys? // "no permissions object"' "$winSettingsPath" | sed 's/^/         /'
        echo '       The bridge merge replaces arrays, so claiming permissions.allow'
        echo '       would wipe the rules Claude Code appends on the Windows side.'
        fail=1
      }

      [ "$fail" = 0 ] || exit 1
      touch $out
    '';
}
