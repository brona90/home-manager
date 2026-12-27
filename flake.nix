{
  description = "Reproducible Home Manager and NixOS configurations";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # A MELPA/ELPA snapshot fresher than the channel's, and the source of
    # the emacs-unstable* attributes when Emacs 31 is worth moving to.
    #
    # It arrived as a transitive input of nix-doom-emacs-unstraightened and was
    # promoted to a direct one so both could share a single node; that input is
    # gone and this one stayed, because pkgs.emacs.pkgs is where every package
    # in modules/emacs/vanilla/package.nix comes from.
    #
    # follows: emacs-overlay's own nixpkgs inputs are read ONLY by its
    # packages/lib/hydraJobs outputs. overlays.default is a plain
    # `final: prev:` taking everything from prev, so the follows target does
    # not change a byte of what gets built -- it exists purely to keep the lock
    # from gaining a third and fourth nixpkgs.
    #
    # It gets NO pinned counterpart for x86_64-darwin: emacs-overlay publishes
    # a single rolling branch with no 26.05 equivalent. See the guard in
    # `checks` for how that is kept honest.
    emacs-overlay = {
      url = "github:nix-community/emacs-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.nixpkgs-stable.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Always-current claude-code: nixpkgs lags npm by several patch releases,
    # so this flake (auto-bumped daily upstream) is the source of truth for
    # the CLI. Its overlay replaces pkgs.claude-code; `nfu` pulls the newest
    # pin each run. Prebuilt binaries available from claude-code.cachix.org.
    claude-code = {
      url = "github:sadjow/claude-code-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Pre-commit / pre-push git hooks (statix/deadnix/alejandra/shellcheck on
    # commit, `nix flake check` on push). Installed into .git/hooks by
    # `nix run .#install-hooks`, which the devShell starts for you -- NOT from
    # the devShell shellHook directly. Evaluating this input is ~19s of the
    # ~42s the old devShell put on every `cd`; the linters were the other ~22s.
    # See lib/dev-shell.nix.
    git-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # TEMPORARY (2026-06-27): pin mise on Darwin only. nixos-unstable's mise
    # 2026.6.11 fails its Rust test suite on the macOS CI runner
    # (oci::layer ...preserve_metadata_dir... panics), breaking the Darwin home
    # build. This is the last channel rev that built mise green (2026.6.0); see
    # pinMiseOnDarwin. Remove this input + the overlay once the channel's mise
    # builds on Darwin again. Linux tracks the channel (mise builds fine there).
    nixpkgs-mise.url = "github:NixOS/nixpkgs/8c3cede7ddc26bd659d2d383b5610efbd2c7a16e";

    # x86_64-darwin pin. Nixpkgs 26.11 dropped the platform outright:
    # legacyPackages.x86_64-darwin throws at the genAttrs level, so EVERY
    # output instantiated for it fails at eval -- packages, apps, checks and
    # devShells, not just the home configuration.
    #
    # config.allowDeprecatedx86_64Darwin = true is now a documented no-op. The
    # live value is the string "force", and that only skips the eval throw: the
    # x86_64 stdenv bootstrap files were deleted in nixpkgs#535508, so a forced
    # eval still dies in stdenv. nixpkgs-26.05-darwin is the last supporting
    # branch and is what upstream's own error message points at.
    #
    # HARD EXPIRY: 26.05 security support ends 2026-12-31. This pin buys the
    # Intel MacBook time, it does not solve anything.
    nixpkgs-darwin-intel.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";

    # Must move in lockstep with the pin above. home-manager master is written
    # against 26.11 and removed x86_64-darwin from its own flakeExposed list in
    # 1817fbe17; driving 26.05 pkgs with master's modules trips its
    # releaseMismatch warning and is explicitly unsupported.
    home-manager-darwin-intel = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs-darwin-intel";
    };
  };

  outputs = {
    nixpkgs,
    home-manager,
    nixos-wsl,
    sops-nix,
    claude-code,
    git-hooks,
    nixpkgs-mise,
    nixpkgs-darwin-intel,
    home-manager-darwin-intel,
    emacs-overlay,
    ...
  }: let
    # Read user configuration.
    # config.local.nix (gitignored) is recursively merged over config.nix:
    # nested attribute sets merge key-by-key, so you only specify the leaves
    # you want to change; lists and scalar values REPLACE the base value
    # wholesale (recursiveUpdate semantics — no list concatenation, e.g.
    # overriding `users` replaces the whole list). Typical uses: git
    # identity, repo/cachix settings, a host module's Homebrew lists.
    # See config.local.nix.example for the format.
    userConfig = let
      base = import ./config.nix;
      local =
        if builtins.pathExists ./config.local.nix
        then import ./config.local.nix
        else {};
    in
      nixpkgs.lib.recursiveUpdate base local;
    repoConfig = userConfig.repo;
    gitConfig = userConfig.git;

    allSystems = ["x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin"];
    forAllSystems = nixpkgs.lib.genAttrs allSystems;

    # Systems that cannot track the channel and are served by a pinned
    # nixpkgs instead. Single source of truth: pkgsFor, the home-manager
    # selection, the mise overlay and devShells all key off isPinned rather
    # than testing the system string themselves, so adding or retiring a
    # pinned platform is one edit here.
    pinnedSystems = ["x86_64-darwin"];
    isPinned = system: builtins.elem system pinnedSystems;

    nixpkgsFor = system:
      if isPinned system
      then nixpkgs-darwin-intel
      else nixpkgs;

    homeManagerFor = system:
      if isPinned system
      then home-manager-darwin-intel
      else home-manager;

    # Setting programs.direnv.package alone isn't enough: something else in
    # the activation closure still pulls vanilla pkgs.direnv and runs its
    # zsh test suite, which hangs the macOS-14 CI runner. Overriding via
    # pkgsFor ensures every consumer of pkgs.direnv gets the patched build.
    skipDirenvChecksOnDarwin = _final: prev:
      nixpkgs.lib.optionalAttrs prev.stdenv.hostPlatform.isDarwin {
        direnv = prev.direnv.overrideAttrs (_: {doCheck = false;});
      };

    # See the nixpkgs-mise input: source mise from a known-good rev on Darwin
    # only, sidestepping the failing test in the channel's current mise.
    #
    # Takes `system` so it can skip pinned platforms. Without that it fires on
    # prev.stdenv.hostPlatform.isDarwin for the pinned pkgs too and splices a THIRD nixpkgs
    # into that closure, to work around a channel bug 26.05 never had.
    pinMiseOnDarwin = system: _final: prev:
      nixpkgs.lib.optionalAttrs (prev.stdenv.hostPlatform.isDarwin && !(isPinned system)) {
        mise = nixpkgs-mise.legacyPackages.${prev.stdenv.hostPlatform.system}.mise;
      };

    pkgsFor = system:
      import (nixpkgsFor system) {
        inherit system;
        config =
          {
            allowUnfree = true;
            # sbcl is marked broken on darwin in nixpkgs-unstable.
            # It's pulled into the home-manager activation eval (transitively
            # via emacs lisp packages) so the eval refuses outright. "ignore"
            # lets eval proceed; if a subsequent build actually invokes sbcl
            # we'll surface the real failure there instead of at eval-time.
            # 26.05 ships pkgs/stdenv/generic/problems.nix as well, so this key
            # is portable across both nixpkgs rather than 26.11-only.
            problems.handlers.sbcl.broken = "ignore";
          }
          # Only meaningful on the pinned branch: 26.05 WARNS about the
          # x86_64-darwin deprecation and this silences it. On 26.11 the same
          # key does nothing whatsoever, so setting it there would be a comment
          # that lies.
          // nixpkgs.lib.optionalAttrs (isPinned system) {
            allowDeprecatedx86_64Darwin = true;
          };
        overlays = [
          # Makes the overlay's MELPA/ELPA snapshot reachable as
          # pkgs.emacs.pkgs, which is the package set
          # modules/emacs/vanilla/package.nix draws its whole explicit list
          # from.
          emacs-overlay.overlays.default
          claude-code.overlays.default
          skipDirenvChecksOnDarwin
          (pinMiseOnDarwin system)
        ];
      };

    # git-hooks.nix config: fast lint (statix/deadnix/alejandra/shellcheck) on
    # every commit. No pre-push `nix flake check`: it takes minutes and holds the
    # push connection open long enough that GitHub drops it (push times out). CI
    # runs `nix flake check` on every push to the remote, and input/nixpkgs bumps
    # are checked locally by hand before pushing (see the workflow notes).
    #
    # NOT referenced by devShells.default any more: it was ~19s of the ~42s of
    # evaluation the old devShell put on every `cd`, and the devShell sits on
    # the interactive path. It reaches .git/hooks through
    # `nix run .#install-hooks` instead -- see lib/dev-shell.nix.
    preCommitFor = system:
      git-hooks.lib.${system}.run {
        src = ./.;
        hooks = import ./lib/pre-commit-hooks.nix;
      };

    # Cheap staleness token for the installed hooks. It has to be computable
    # WITHOUT evaluating git-hooks.nix -- that is the whole point -- so it
    # hashes the files that actually determine what gets installed, rather than
    # the derivations they produce. A handful of hashFile calls on small files;
    # the devShell shellHook carries the result as a literal.
    #
    # The hook set and the lock the tools are resolved from were the original
    # two. The three script bodies are here because they were an oversight:
    # `install-hooks` writes lib/warm-direnv.sh and lib/link-pc-config.sh into
    # .git/hooks as store paths, and lib/install-hooks.sh decides what else
    # lands there, so editing any of them changes the installed hooks while
    # leaving the stamp -- and therefore every existing clone -- unmoved. The
    # bug that exposed this was a change to the hook BODIES with no change to
    # flake.lock. Hashing flake.nix instead is still wrong: it moves on every
    # unrelated edit and would force a reinstall each time.
    devHooksStamp =
      builtins.hashString "sha256"
      (builtins.hashFile "sha256" ./flake.lock
        + builtins.hashFile "sha256" ./lib/pre-commit-hooks.nix
        + builtins.hashFile "sha256" ./lib/install-hooks.sh
        + builtins.hashFile "sha256" ./lib/warm-direnv.sh
        + builtins.hashFile "sha256" ./lib/link-pc-config.sh);

    # One definition, two consumers: packages.lint-tools (what verify.sh and
    # ci.yml resolve, per the lint-tools-pinned guard) and the devShell -- which
    # reaches it INDIRECTLY, through .direnv/lint-tools, rather than naming the
    # derivation. Evaluating this set costs ~31s and the devShell is on the
    # `cd` path; see lib/dev-shell.nix.
    lintToolsFor = system: (pkgsFor system).callPackage ./lib/lint-tools.nix {};

    devShellFor = system:
      import ./lib/dev-shell.nix {
        pkgs = pkgsFor system;
        preCommit = preCommitFor system;
        lintTools = lintToolsFor system;
        hooksStamp = devHooksStamp;
      };

    homeDirectoryFor = {
      system,
      username,
    }:
      if nixpkgs.lib.hasInfix "darwin" system
      then "/Users/${username}"
      else "/home/${username}";

    mkHomeConfiguration = {
      system,
      username,
      # Host module name resolved from the users.*.hosts mapping in
      # config.nix; null means "generic platform profile only".
      host ? null,
      # The homeConfigurations attribute this is published under. `hms' and
      # `hmn' name it, so a second machine on the same system cannot switch
      # itself to the first one's profile.
      configName ? "${username}@${system}",
    }: let
      pkgs = pkgsFor system;
      homeDirectory = homeDirectoryFor {inherit system username;};
      isDarwin = nixpkgs.lib.hasInfix "darwin" system;
      isLinux = !isDarwin;
    in
      (homeManagerFor system).lib.homeManagerConfiguration {
        inherit pkgs;
        extraSpecialArgs = {inherit gitConfig userConfig;};
        modules =
          [
            sops-nix.homeManagerModules.sops
            ./modules/zsh.nix
            ./modules/git.nix
            ./modules/gpg.nix
            ./modules/btop.nix
            ./modules/dev-tools.nix
            ./modules/emacs/default.nix
            ./modules/emacs-doctor/default.nix
            ./modules/tmux/default.nix
            ./modules/tmux-helper/default.nix
            ./modules/sops.nix
            ./modules/docker-terminal.nix
            ./modules/emacs-mcp.nix
            ./modules/claude-code.nix
            ./modules/claude-specflow.nix
            ./modules/claude-skills.nix
            ./modules/claude-kg/default.nix
            ./modules/ollama/default.nix
            ./modules/searxng/default.nix
            ./modules/orrery-mcp/default.nix
            ./modules/bench-refresh.nix
            ./modules/claude-scottapp-agents.nix
            # Shared, not Linux-only: modules/gpg.nix and modules/claude-code.nix
            # contribute to my.windowsBridge.files unconditionally, so the option
            # has to be DECLARED everywhere even though its config block only
            # ever fires on the WSL host (enabled in home/hosts/wsl.nix).
            ./modules/windows-bridge.nix
            ./home/common.nix
          ]
          ++ (
            if isLinux
            then [./home/linux.nix]
            else [
              ./home/darwin.nix
              ./modules/zscaler-bypass.nix
              ./modules/displayplacer.nix
            ]
          )
          # Machine-specific layer (Homebrew lists, build farm, WSL interop,
          # Zscaler bypass, ...) — see the users.*.hosts mapping in config.nix.
          ++ nixpkgs.lib.optional (host != null) (./home/hosts + "/${host}.nix")
          ++ [
            {
              home = {
                inherit username homeDirectory;
                stateVersion = "25.05";
              };

              my = {
                tmux.enable = true;
                tmux.theme.preset = "nord";
                tmuxHelper.enable = true;
                emacs = {
                  enable = true;
                  # The only Emacs, on every platform. Doom was retired here;
                  # see modules/emacs/vanilla/DESIGN.md for what this config
                  # is and modules/emacs/default.nix for what went with it.
                  package = pkgs.callPackage ./modules/emacs/vanilla/package.nix {};
                };
                emacsDoctor.enable = true;
                zsh.extraAliases.hms = ''home-manager switch --flake "$HOME/.config/home-manager#${configName}" -b backup'';
                zsh.extraAliases.hmn = ''home-manager news --flake "$HOME/.config/home-manager#${configName}"'';
              };
            }
          ];
      };

    # Generate homeConfigurations from config.nix
    homeConfigs =
      builtins.foldl' (
        acc: user:
          acc
          // builtins.foldl' (
            inner: system:
              inner
              // {
                "${user.username}@${system}" = mkHomeConfiguration {
                  inherit system;
                  inherit (user) username;
                  host = (user.hosts or {}).${system} or null;
                };
              }
          ) {}
          user.systems
          // nixpkgs.lib.mapAttrs' (
            hostname: named: let
              configName = "${user.username}@${hostname}";
            in
              nixpkgs.lib.nameValuePair configName (mkHomeConfiguration {
                inherit (user) username;
                inherit (named) system host;
                inherit configName;
              })
          ) (user.namedHosts or {})
      ) {}
      userConfig.users;

    # All users that support a given system
    usersForSystem = system:
      builtins.filter (user: builtins.elem system user.systems) userConfig.users;

    # Find the first user that supports a given system.
    # CAVEAT: this head-pick is only safe for single-user contexts (CI's
    # packages.default, the Linux dockerImage). On shared systems like
    # aarch64-darwin (gfoster + 888973) it returns gfoster; use the
    # per-user packages."home-<username>" outputs or apps.default (which
    # resolves $USER at runtime) instead.
    userForSystem = system: let
      matchingUsers = usersForSystem system;
    in
      if matchingUsers != []
      then builtins.head matchingUsers
      else null;

    # Docker image name from config
    dockerImageName = "${repoConfig.dockerHubUser}/terminal";

    nixosConfigs.nixos = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      specialArgs = {inherit userConfig gitConfig;};
      modules = [
        nixos-wsl.nixosModules.default
        sops-nix.nixosModules.sops
        ./hosts/wsl/configuration.nix
      ];
    };
  in {
    nixosConfigurations = nixosConfigs;

    homeConfigurations = homeConfigs;

    packages = forAllSystems (
      system: let
        user = userForSystem system;
        pkgs = pkgsFor system;
        isLinux = !(nixpkgs.lib.hasInfix "darwin" system);

        # Per-user activation packages: every user on this system is
        # addressable as packages."home-<username>" regardless of the
        # userForSystem head-pick (e.g. .#home-888973 on aarch64-darwin).
        perUserPackages = builtins.listToAttrs (
          map (u: {
            name = "home-${u.username}";
            value = homeConfigs."${u.username}@${system}".activationPackage;
          }) (usersForSystem system)
        );

        # The same for users.*.namedHosts: packages."home-<username>-<hostname>".
        perNamedHostPackages = nixpkgs.lib.mergeAttrsList (
          map (u:
            nixpkgs.lib.mapAttrs' (hostname: _:
              nixpkgs.lib.nameValuePair "home-${u.username}-${hostname}"
              homeConfigs."${u.username}@${hostname}".activationPackage)
            (nixpkgs.lib.filterAttrs (_: n: n.system == system) (u.namedHosts or {})))
          userConfig.users
        );
      in
        perUserPackages
        // perNamedHostPackages
        // {
          tmux-helper = pkgs.callPackage ./modules/tmux-helper/package.nix {};

          # The linters every gate in this repo runs, pinned to this flake's
          # nixpkgs. modules/emacs/vanilla/verify.sh and ci.yml's lint job
          # both resolve THIS derivation rather than `nix run nixpkgs#<tool>`,
          # which reads the runner's registry and silently gave the two
          # different versions of shellcheck (red CI, PR #21). Deliberately
          # NOT gated to one system: cross-machine agreement is the point.
          #
          # It is also what the devShell puts on PATH, indirectly: evaluating
          # this set costs ~31s, so `nix run .#install-hooks` materialises it
          # at .direnv/lint-tools (GC-rooted) and the shellHook adds that
          # directory, rather than the devShell naming the derivation and
          # paying for it on every `cd`. See lib/dev-shell.nix.
          lint-tools = lintToolsFor system;
        }
        # emacs-doctor is Linux-only (systemd/proc/WSLg); expose it only there
        # so darwin `nix flake check` doesn't try to build an unsupported pkg.
        // nixpkgs.lib.optionalAttrs isLinux {
          emacs-doctor = pkgs.callPackage ./modules/emacs-doctor/package.nix {};
          # Linux-gated for the same reason as emacs-doctor: `nix flake check`
          # runs under forAllSystems, and an ungated attribute makes it try to
          # BUILD this on darwin.
          emacs-vanilla = pkgs.callPackage ./modules/emacs/vanilla/package.nix {};
        }
        // (
          if user != null
          then let
            inherit (user) username;
            homeDirectory = homeDirectoryFor {inherit system username;};
            configKey = "${username}@${system}";
          in
            {
              # Head-picked first matching user — kept for CI convenience.
              # On multi-user systems prefer packages."home-<username>".
              default = homeConfigs.${configKey}.activationPackage;
            }
            // (
              if isLinux
              then {
                dockerImage = import ./lib/docker-image.nix {
                  inherit pkgs homeDirectory username;
                  homeConfiguration = homeConfigs.${configKey};
                  imageName = dockerImageName;
                };
                # CI variant: executable that streams the image tarball to
                # stdout for `./result | docker load` — no tar.gz in the
                # store, no layer-assembly scratch (runner disk pressure).
                dockerImageStream = import ./lib/docker-image.nix {
                  inherit pkgs homeDirectory username;
                  homeConfiguration = homeConfigs.${configKey};
                  imageName = dockerImageName;
                  stream = true;
                };
                # Slim rescue-shell image: zsh + tmux + git + core CLI, no
                # home-manager closure (editors/LSPs). ~240MB vs multi-GB.
                # Usage: $(nix build .#dockerImageSlim --print-out-paths) | docker load
                dockerImageSlim = import ./lib/docker-image.nix {
                  inherit pkgs homeDirectory username;
                  profile = "slim";
                  imageName = "${dockerImageName}-slim";
                  stream = true;
                };
              }
              else {}
            )
          else {}
        )
    );

    apps = forAllSystems (
      system: let
        user = userForSystem system;
        pkgs = pkgsFor system;
        isLinux = !(nixpkgs.lib.hasInfix "darwin" system);
      in
        {
          # Resolves the invoking user at runtime, so the same `nix run`
          # activates the correct config on multi-user systems (e.g. both
          # gfoster and 888973 on aarch64-darwin) instead of head-picking.
          default = {
            type = "app";
            meta.description = "Activate home-manager configuration for the current user";
            program = "${pkgs.writeShellApplication {
              name = "activate-home";
              # A machine listed under users.*.namedHosts takes its own
              # configuration, not the one its system is mapped to.
              text = ''
                config="$USER@${system}"
                named="$USER@$(uname -n)"
                case " ${toString (builtins.attrNames homeConfigs)} " in
                  *" $named "*) config="$named" ;;
                esac
                echo "Activating home-manager configuration for $config..."
                home-manager switch --flake "$HOME/.config/home-manager#$config" -b backup
              '';
            }}/bin/activate-home";
          };
        }
        // (
          if user != null && isLinux
          then {
            docker-test = import ./lib/docker-test-app.nix {
              inherit pkgs;
              homeDirectory = homeDirectoryFor {
                inherit system;
                inherit (user) username;
              };
              imageName = dockerImageName;
            };
          }
          else {}
        )
        # Pinned systems have no git-hooks.lib (see the devShells comment), so
        # naming the installer there would re-trigger the 26.11 throw.
        // nixpkgs.lib.optionalAttrs (!isPinned system) {
          # The expensive half of the old devShell shellHook, lifted out of the
          # `cd` path. devShells.default runs this itself when the installed
          # hooks are missing (foreground) or stale (background); it is exposed
          # as an app so it is also runnable by hand, which is the documented
          # recovery when either of those goes wrong.
          install-hooks = {
            type = "app";
            meta.description = "Install the pre-commit git hooks and the linter bundle into this clone";
            program = "${(devShellFor system).installHooks}/bin/install-hooks";
          };
        }
        // {
          tmux-helper-install = {
            type = "app";
            meta.description = "Install /usr/local/bin/tmux-helper for stable BT-fingerprintable path on macOS";
            program = "${import ./modules/tmux-helper/install-script.nix {
              inherit pkgs;
              helperPackage = pkgs.callPackage ./modules/tmux-helper/package.nix {};
            }}/bin/tmux-helper-install";
          };

          tmux-experimental = let
            helperPkg = pkgs.callPackage ./modules/tmux-helper/package.nix {};
            helperBin = "${helperPkg}/bin/tmux-helper";
            themesJson =
              pkgs.writeText "tmux-themes.json"
              (builtins.toJSON (import ./modules/tmux/themes.nix));
            confText = import ./modules/tmux/conf-experimental.nix {
              inherit helperBin;
              defaultThemePreset = "molokai";
            };
            conf = pkgs.writeText "tmux-experimental.conf" confText;
          in {
            type = "app";
            meta.description = "tmux-helper config on the parallel `experimental` socket (same config as the default one)";
            program = "${pkgs.writeShellApplication {
              name = "tmux-experimental";
              runtimeInputs = [pkgs.tmux];
              text = ''
                export TMUX_HELPER_CONF=${conf}
                export TMUX_HELPER_THEMES=${themesJson}
                exec tmux -L experimental -f ${conf} new-session
              '';
            }}/bin/tmux-experimental";
          };

          # Throwaway foreground Emacs for trying a config change without an
          # `hms`, mirroring `nix run .#tmux-experimental`.
          #
          # --init-directory points at a READ-ONLY store path deliberately:
          # this run IS the test that early-init.el has redirected every
          # writable path (eln-cache, custom.el, auto-save, recentf, transient)
          # out of user-emacs-directory. If it tries to write into the store,
          # the redirect is incomplete -- fix early-init.el, do not make the
          # directory writable.
          #
          # No --daemon: it opens no server socket, so it cannot collide with
          # the running daemon.
          emacs-vanilla = let
            vanilla = pkgs.callPackage ./modules/emacs/vanilla/package.nix {};
          in {
            type = "app";
            meta.description = "Throwaway foreground Emacs from this flake, no daemon and no socket";
            program = "${pkgs.writeShellApplication {
              name = "emacs-vanilla";
              text = ''
                exec ${vanilla}/bin/emacs \
                  --init-directory=${vanilla.configDir} "$@"
              '';
            }}/bin/emacs-vanilla";
          };
        }
    );

    devShells = forAllSystems (
      system: let
        pkgs = pkgsFor system;
      in {
        # `direnv allow` (or `nix develop`) bootstraps the git hooks through
        # this shellHook and keeps them current -- but it does the expensive
        # part out of line, in `nix run .#install-hooks`. See lib/dev-shell.nix
        # for why, with the measurements: naming git-hooks.nix and the linters here cost ~42s
        # of evaluation on the first `cd` after every weekly flake.lock bump.
        #
        # Pinned systems get a bare shell. git-hooks.lib.<system> is built from
        # legacyPackages.<system> of the FOLLOWED (channel) nixpkgs, so merely
        # naming it for a dropped platform re-triggers the 26.11 throw no matter
        # which nixpkgs pkgsFor returned. The hooks are a contributor
        # convenience, not a build input, so the Intel Mac goes without.
        default =
          if isPinned system
          then pkgs.mkShell {}
          else (devShellFor system).shell;
      }
    );

    # Every guard lives in checks/, one file per concern, so that two branches
    # touching two different guards do not conflict. checks/default.nix
    # documents the interface; everything the guards need is passed explicitly
    # below, because nothing under checks/ can see this `let`.
    checks = forAllSystems (
      system:
        import ./checks {
          inherit (nixpkgs) lib;
          inherit system homeConfigs nixosConfigs userForSystem devShellFor;
          pkgs = pkgsFor system;
        }
    );
  };
}
