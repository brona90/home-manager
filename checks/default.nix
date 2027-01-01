# The `nix flake check` guard set: one file per concern, merged here.
#
# flake.nix's `checks` output is nothing but `forAllSystems (system: import
# ./checks {...})`. That is the whole reason this directory exists: the guards
# used to be a single 400-line attrset in flake.nix, so every branch that added
# or touched one edited the same lines and conflicted with every other branch
# that did. Two guards in two files now merge cleanly.
#
# ADDING A GUARD: put it in the file for its concern, or add a new file and one
# `// import ./<file>.nix {...}` line below. Guard ATTRIBUTE NAMES are
# load-bearing -- `nix build .#checks.x86_64-linux.<name>` is how a single guard
# is run by hand, and README.md, .github/SETUP.md and
# modules/claude-skills/skills/nix-home-manager/SKILL.md all name them in prose.
# Renaming one is a documentation change as well as a code change.
#
# INPUTS. Everything below is passed explicitly from flake.nix's top-level
# `let`; no file in this directory can see that scope, so this list is the
# complete interface between the flake and its guards.
#
#   lib           -- nixpkgs.lib.
#   pkgs          -- `pkgsFor system`: this flake's nixpkgs for the system being
#                    checked, overlays and config already applied.
#   system        -- the system double being checked. Used only for the
#                    x86_64-linux gate below.
#   homeConfigs   -- the whole homeConfigurations attrset, keyed
#                    "<username>@<system>". Read for the rendered
#                    .claude/settings.json (both the WSL file and the managed
#                    fragment for the Windows one), so the guards see what
#                    activation would write rather than what a module source says.
#   nixosConfigs  -- the whole nixosConfigurations attrset, for the guard on
#                    what the NixOS-WSL trial distro runs beside Debian.
#   userForSystem -- system -> the config.nix user head-picked for that system
#                    (or null); paired with homeConfigs to build the key above.
#   devShellFor   -- system -> lib/dev-shell.nix's output set.
#
# The last two are passed as FUNCTIONS rather than as already-applied values on
# purpose. `devShellFor` reaches git-hooks.lib.<system>, which is built from the
# followed (channel) nixpkgs and throws for the dropped x86_64-darwin platform;
# keeping it unapplied until inside the x86_64-linux branch means it is never
# forced anywhere it would throw. userForSystem follows it for symmetry, and
# because it returns null on a system with no configured user.
{
  lib,
  pkgs,
  system,
  homeConfigs,
  nixosConfigs,
  userForSystem,
  devShellFor,
}:
# Ordinary builds, every system.
import ./tmux-helper.nix {inherit pkgs;}
# Regression guards for resolved review findings. Pure-eval + trivial
# builds; defined once on x86_64-linux (the guarded content is identical
# across systems). `nix flake check` fails if any future change
# reintroduces these.
// lib.optionalAttrs (system == "x86_64-linux") (
  let
    user = userForSystem system;
    settingsText =
      homeConfigs."${user.username}@${system}".config.home.file.".claude/settings.json".text;
    # The Windows-side counterpart: the managed fragment
    # modules/windows-bridge.nix merges into C:\Users\<winuser>\.claude\settings.json.
    # Contributed unconditionally by modules/claude-code.nix, so it is present on
    # every configuration and readable here whether or not the bridge is enabled
    # for this host.
    winSettingsText =
      homeConfigs."${user.username}@${system}".config.my.windowsBridge.files.claude-settings.text;
    # Every MCP server activation merges into ~/.claude.json, whichever
    # module contributed it. Read here rather than in the guard so the guard
    # sees the merged result and not one module's source.
    mcpServers =
      homeConfigs."${user.username}@${system}".config.my.claudeCode.mcpServers;
    # Every Windows-side path the flake claims. A list of targets rather than the
    # files attrset: the surface guard asks "is this still crossing at all",
    # which is a question about the target set and nothing else.
    winTargets =
      lib.mapAttrsToList (_: f: f.target)
      homeConfigs."${user.username}@${system}".config.my.windowsBridge.files;
    # The merged ones, with their names, for the no-store-path guard. Selected by
    # MODE rather than by name so that a merged file added later is scanned the
    # moment it is declared: a store path is survivable in an owned file, which
    # is rewritten in full on every switch, and is not survivable in a merged one,
    # which nothing revisits between switches.
    winMergedFiles =
      lib.mapAttrsToList (name: f: {
        inherit name;
        inherit (f) target text;
      })
      (lib.filterAttrs (_: f: f.mode == "merge-json")
        homeConfigs."${user.username}@${system}".config.my.windowsBridge.files);
    # Every home-path/bin name the Windows side is told to run, from both
    # kinds of contribution. Read from the option values rather than by grepping
    # the rendered fragments, so the guard is asking about what the modules
    # DECLARED -- a name misspelled identically in both places is still caught,
    # because the profile is the third party to the comparison.
    winProfileBins = let
      cc = homeConfigs."${user.username}@${system}".config.my.claudeCode;
      fromHooks =
        map (h: h.windowsProfileBin)
        (cc.sessionStartCommands ++ cc.sessionEndCommands ++ cc.userPromptSubmitCommands);
      fromMcp = lib.mapAttrsToList (_: s: s.windowsProfileBin) cc.mcpServers;
    in
      lib.filter (n: n != null) (fromHooks ++ fromMcp);
    dev = devShellFor system;
  in
    import ./claude-settings.nix {inherit pkgs settingsText;}
    # Both renderings, because the rule is the same on both sides and the
    # Windows one is the file claude-settings.nix has never been able to see.
    // import ./claude-delete-prompt.nix {inherit pkgs settingsText winSettingsText;}
    // import ./claude-home-guard.nix {
      inherit pkgs settingsText;
      homeWriteGuard = homeConfigs."${user.username}@${system}".config.my.claudeCode.homeWriteGuardPackage;
      homeDirectory = homeConfigs."${user.username}@${system}".config.home.homeDirectory;
    }
    // import ./windows-bridge.nix {
      inherit lib pkgs settingsText winSettingsText winTargets winMergedFiles winProfileBins;
      hookViaServiceText =
        (homeConfigs."${user.username}@${system}".config.my.windowsBridge.files.claude-hook-via-service or {text = "";}).text;
      # A Windows hook command names a binary under the active generation's
      # home-path/bin. Whether that binary is IN it is a fact about home.packages, not about
      # the fragment, so the guard needs both halves to compare them.
      homeWriteGuard = homeConfigs."${user.username}@${system}".config.my.claudeCode.homeWriteGuardPackage;
      homePackages = homeConfigs."${user.username}@${system}".config.home.packages;
    }
    // import ./docker-terminal.nix {inherit pkgs;}
    // import ./emacs-gate.nix {inherit pkgs;}
    // import ./lint-tools.nix {inherit pkgs;}
    // import ./dev-shell.nix {inherit pkgs dev;}
    // import ./shell-scripts.nix {inherit pkgs;}
    // import ./ollama.nix {
      inherit pkgs;
      ollamaUnit = homeConfigs."${user.username}@${system}".config.systemd.user.services.ollama;
      ollamaModelsUnit = homeConfigs."${user.username}@${system}".config.systemd.user.services.ollama-models;
      inherit (homeConfigs."${user.username}@${system}".config.my.ollama) residentModels cudaArch;
      kgHook = homeConfigs."${user.username}@${system}".config.my.claudeKg.promptRecallHookPackage;
      kgSessionHook = homeConfigs."${user.username}@${system}".config.my.claudeKg.sessionStartHookPackage;
      kgPackage = homeConfigs."${user.username}@${system}".config.my.claudeKg.package;
    }
    // import ./service-binds.nix {
      inherit pkgs;
      # The docker-backed services, read from the built configuration. Named
      # explicitly rather than discovered: a unit missing from here is a
      # visible omission, and an attribute that stops existing fails eval.
      units = {
        inherit
          (homeConfigs."${user.username}@${system}".config.systemd.user.services)
          qdrant
          searxng
          ;
      };
    }
    // import ./switch-safety.nix {
      inherit lib pkgs;
      # Every top-level generated user unit file, keyed by its file name. Taken
      # from xdg.configFile -- where home-manager's systemd module puts them --
      # so the guard reads the file sd-switch reads. The `[^/]+' excludes the
      # <target>.wants/ symlinks, which are the same files again.
      unitFiles =
        lib.mapAttrs' (name: f: lib.nameValuePair (baseNameOf name) f.source)
        (lib.filterAttrs
          (name: _: builtins.match "systemd/user/[^/]+[.](service|timer)" name != null)
          homeConfigs."${user.username}@${system}".config.xdg.configFile);
    }
    // import ./branch-policy.nix {inherit pkgs;}
    // import ./nixos-trial.nix {
      inherit lib pkgs;
      home = homeConfigs."${user.username}@nixos".config;
      nixos = nixosConfigs.nixos.config;
    }
    // import ./mcp-servers.nix {inherit lib pkgs mcpServers;}
)
