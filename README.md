# Home Manager Configuration

A reproducible, cross-platform development environment using [Nix](https://nixos.org/) flakes.

## What's Included

| Tool | Description |
|------|-------------|
| [Emacs](modules/emacs/vanilla) | Hand-built Emacs 30 config — no distribution, an explicit Nix package list, evil + an `SPC` leader, org/org-gcal, Claude Code integration, LilyPond. Reached as `em` / `emt`. Replaced Doom Emacs; see [DESIGN.md](modules/emacs/vanilla/DESIGN.md) for what it does and why, and [RETIRING-DOOM.md](modules/emacs/RETIRING-DOOM.md) for the leftovers a human has to clear. |
| [tmux + tmux-helper](modules/tmux-helper) | Helper-driven tmux config: 50 keybinds, 25 themes (`prefix T` to cycle), fzf popup pickers (`prefix s/w/./P`), SSH-aware status bar, smart-status indicators (git branch / nix-shell / active-LLM), copy-mode `o` opens selection in emacsclient. Replaces the 94 KB gpakosz config with a few hundred lines of native tmux + a one-shot Go binary (~2,100 LOC). |
| [Oh My Zsh](https://ohmyz.sh/) | Zsh framework with plugins: `git`, `z`, `zsh-fast-syntax-highlighting`, `zsh-history-substring-search` |
| [Starship](https://starship.rs/) | Fast, customizable shell prompt |
| [mise](https://mise.jdx.dev/) | Polyglot runtime manager. Used **per-project only** via `direnv use_mise` -- the global zsh integration is intentionally off (5+ s/prompt cost on WSL). Globally needed runtimes live in nixpkgs (`home.packages`). |
| [btop](https://github.com/aristocratos/btop) | Resource monitor with TUI |
| [dev toolchain](modules/dev-tools.nix) | `my.devTools.enable` — compilers (gcc/cmake/make/pkg-config), formatters (alejandra, stylua, black, isort, prettier, gofumpt, shfmt), linters, debuggers, `lazygit`, `delta`, and the VictorMono Nerd Font on Linux. **Not a safe thing to disable:** Emacs compiles vterm and treesit grammars at runtime with the compilers in here. Language servers are *not* here — they live beside the config that hooks them, in `modules/emacs/default.nix`. |
| [fzf](https://github.com/junegunn/fzf) | Fuzzy finder |
| [ripgrep](https://github.com/BurntSushi/ripgrep) | Fast grep replacement |
| [fd](https://github.com/sharkdp/fd) | Fast find replacement |
| [bat](https://github.com/sharkdp/bat) | Cat with syntax highlighting |
| [direnv](https://direnv.net/) | Per-directory environment variables |
| [sops-nix](https://github.com/Mic92/sops-nix) | Encrypted secrets management with [age](https://github.com/FiloSottile/age) |

## Concepts

**[Nix Flakes](https://nixos.wiki/wiki/Flakes)** — A pure, reproducible way to manage Nix projects with locked dependencies. Think `package-lock.json` but for your entire system.

**[Home Manager](https://github.com/nix-community/home-manager)** — Manages user dotfiles and packages declaratively. Instead of manually editing `~/.zshrc`, you define it in Nix and rebuild.

**Modules** — Reusable configuration units. Each tool (zsh, git, emacs) has its own module in `modules/` with options you can enable/configure.

## Quick Start

```bash
# Bootstrap on fresh system (interactive - prompts for username)
# Works piped (prompts read from /dev/tty); process substitution also works:
#   bash <(curl -fsSL https://raw.githubusercontent.com/brona90/home-manager/master/bootstrap.sh)
curl -fsSL https://raw.githubusercontent.com/brona90/home-manager/master/bootstrap.sh | bash

# Or if already have nix and repo cloned:
home-manager switch --flake "$HOME/.config/home-manager#USERNAME@SYSTEM" -b backup
```

Bootstrap requires Nix to be installed first (it prints the [Determinate installer](https://install.determinate.systems) command if missing) and uses `sudo` once to add you to Nix `trusted-users`.

## Forking This Repo

This repo is designed to be easily forked:

1. **Fork on GitHub**

2. **Update `config.nix`:**
   ```nix
   {
     repo = {
       owner = "your-github-username";
       name = "home-manager";
       dockerHubUser = "your-dockerhub-username";  # or same as owner
       cachixCache = "your-cachix-cache";          # optional
       cachixPublicKey = "your-cache.cachix.org-1:..."; # from app.cachix.org → Settings
     };
     users = [
       { username = "yourusername"; systems = [ "x86_64-linux" ]; }
     ];
     git = {
       userName = "Your Name";
       userEmail = "your@email.com";
       signingKey = "YOUR_GPG_KEY_ID";  # GPG key for commit signing
     };
   }
   ```

3. **Run bootstrap** (it will prompt for your fork URL)

4. **(Optional) Keep personal git identity out of git** — copy `config.local.nix.example` to `config.local.nix` (gitignored) and put your `userName`, `userEmail`, and `signingKey` there instead of `config.nix`.

5. **(Optional) Configure CI** - See [.github/SETUP.md](.github/SETUP.md)

## Commands

### General

| Command | Description |
|---------|-------------|
| `hms`   | Home Manager switch (rebuild config) |
| `hmn`   | `home-manager news` for the same flake — the release notes for what changed under you |
| `nrs`   | NixOS rebuild switch (for the [NixOS-WSL trial](#nixos-wsl-trial) distro; defined in `home/hosts/wsl.nix`) |
| `em`    | Emacs client (GUI frame, TTY when there is no display). Starts the daemon if it is not answering. |
| `emt`   | Same, always a terminal frame |
| `emacs-doctor` | Inspect/reset/monitor the Emacs daemon + WSL health (`status`, `reset`/`fix`, `gui-probe`, `watch`, `version`) — Linux only |
| `terminal` | Run the dev Docker image (`modules/docker-terminal.nix`). Aliases: `term-clean` = plain `terminal`, an ephemeral container; `term-persist` = `--persistent`; `term-here` = `--workspace .`, mounting the cwd |
| `dev-disk` | Show disk usage for Nix, Docker, mise, etc. |
| `dev-clean` | Interactive cleanup of all dev tools |

### Nix (n = nix)

| Command | Description |
|---------|-------------|
| `nfu`   | Nix flake update |
| `ncg`   | Nix collect garbage (basic) |
| `ncgd`  | Nix collect garbage + delete old generations |
| `nco`   | Nix store optimise (deduplicate) |
| `nsc`   | Nix store clean (gc -d + optimise) |

### Docker (d = docker)

| Command | Description |
|---------|-------------|
| `dps`   | Docker ps |
| `dpsa`  | Docker ps -a |
| `di`    | Docker images |
| `dcp`   | Docker clean prune (unused containers/networks) |
| `dcpa`  | Docker clean prune all (+ unused images) |
| `dcpv`  | Docker clean prune volumes |
| `dcpb`  | Docker clean prune builder cache |
| `dca`   | Docker clean all (everything) |

### Mise (m = mise)

| Command | Description |
|---------|-------------|
| `mcp`   | Mise clean prune (remove unused versions) |
| `mcc`   | Mise cache clear |
| `mca`   | Mise clean all (prune + cache) |

### Cache

| Command | Description |
|---------|-------------|
| `ccc`   | Clear ~/.cache (careful!) |

### Git (g = git)

| Command | Description |
|---------|-------------|
| `gs`    | git status |
| `ga`    | git add -A |
| `gd`    | git diff |
| `gl`    | git log (graph) |
| `gla`   | git log --all (graph) |
| `gco`   | git checkout |
| `gnb`   | git checkout -b (new branch) |
| `gpl`   | git pull |
| `gf`    | git fetch |
| `gb`    | git branch |
| `gm`    | git merge |
| `gr`    | git remote -v |

### GPG / YubiKey (WSL)

| Command | Description |
|---------|-------------|
| `gpg-restart` | Reset the Windows Gpg4win bridge and bridge service (use after reinserting YubiKey) |

### Secrets

| Command | Description |
|---------|-------------|
| `github-token` | Print GitHub token |
| `dockerhub-token` | Print Docker Hub token |

## Structure

```
.
├── flake.nix              # Main entry point, defines inputs and outputs
├── flake.lock             # Pinned inputs (bumped weekly by update-flake.yml)
├── config.nix             # User & repo configuration (edit this!)
├── config.local.nix.example  # Template for gitignored local git identity/overrides
├── bootstrap.sh           # Fresh-machine installer (Nix check, sops setup, first switch)
├── CLAUDE.md              # Repo-scope instructions for Claude Code
├── .mcp.json              # Project-scope MCP server registrations
├── .envrc                 # `use flake` — see "Dev shell and git hooks"
├── .sops.yaml             # age public keys (safe to commit)
├── home/                  # Home Manager profiles
│   ├── common.nix         # Shared across all systems
│   ├── linux.nix          # Linux-specific (platform-generic)
│   ├── darwin.nix         # macOS-specific (platform-generic + shared brew-sync)
│   └── hosts/             # Machine-specific layers (mapped via users.*.hosts in config.nix)
│       ├── wsl.nix        # gfoster's WSL box: build farm, GPG bridge, /mnt/c aliases
│       ├── wsl-nixos-trial.nix  # the same, minus what Debian already runs (gfoster@nixos)
│       ├── personal-mac.nix  # Personal MacBooks: Homebrew lists
│       └── corp-mac.nix   # Corporate Mac: Homebrew lists + Zscaler bypass
├── hosts/                 # NixOS configurations (unrelated to home/hosts/)
│   ├── common/            # Shared NixOS settings
│   └── wsl/               # NixOS-WSL: configuration.nix, cutover.nix (off until Debian is retired)
├── modules/               # Reusable Home Manager modules
│   ├── zsh.nix            # Shell config with oh-my-zsh, starship, mise, direnv
│   ├── git.nix            # Git + GPG signing
│   ├── gpg.nix            # GPG agent + YubiKey bridge (forwardToWindows)
│   ├── btop.nix           # System monitor
│   ├── dev-tools.nix      # Compilers, formatters, linters, debuggers, CLI utilities
│   ├── sops.nix           # Secrets management (sops-nix + age)
│   ├── docker-terminal.nix  # `terminal` wrapper for the Docker dev image
│   ├── displayplacer.nix  # macOS display layout (darwin only)
│   ├── zscaler-bypass.nix # Route-only Zscaler bypass (darwin only)
│   ├── claude-code.nix    # Claude Code CLI settings, hooks, MCP server merging
│   ├── claude-skills.nix  # User-scope skills + subagents ->
│   │   └── claude-skills/ #   skills/{nix-home-manager,org-elisp,wsl-interop},
│   │                      #   agents/{consumer-sweeper,elisp-batch-engineer,nix-module-author}
│   ├── claude-specflow.nix  # /specflow scaffolder ->
│   │   └── claude-specflow/ #   commands/, templates/specflow/{agents,commands,hooks,rules},
│   │                        #   tests/branch-policy-matrix.sh (guarded by branch-policy-hook)
│   ├── claude-kg/         # Local knowledge-graph MCP server + Qdrant (my.claudeKg)
│   │                      #   default.nix, package.nix, src/, README.md
│   ├── ollama/            # The Ollama model server claude-kg embeds with (my.ollama)
│   │                      #   default.nix, package.nix (pinned vendor bundle; see
│   │                      #   its header for why not pkgs.ollama-cuda)
│   ├── searxng/           # Local SearXNG metasearch + web_search MCP (my.searxng)
│   │                      #   default.nix, package.nix, settings.yml, src/, README.md
│   ├── orrery-mcp/        # MCP server for the Orrery dashboard (source NOT vendored here)
│   │                      #   default.nix, python-env.nix (mcp 2.x, pinned)
│   ├── porkbun-mcp/       # @porkbunllc/mcp-server built from a pinned tarball (package.nix)
│   ├── bench-refresh.nix  # hourly Bench rebuild + republish (my.benchRefresh)
│   ├── claude-scottapp-agents.nix  # ScottApp subagents at user scope (my.scottappAgents)
│   ├── emacs-mcp.nix      # Emacs MCP server module
│   ├── emacs-mcp-server.py  # MCP stdio server bridging Claude Code -> emacsclient
│   ├── emacs/             # Emacs
│   │   ├── default.nix    # the package, the daemon unit, language servers, em/emt
│   │   ├── RETIRING-DOOM.md  # leftovers a human must clear after the switch
│   │   └── vanilla/       # Hand-built Emacs 30: package.nix (explicit package
│   │                      #   list) + config/{early-init,init}.el, config/lisp/*.el
│   │                      #   + DESIGN.md, verify.sh/verify.el (the gate)
│   ├── emacs-doctor/      # Go CLI: daemon health, reset, gui-probe, watch (Linux only)
│   ├── tmux/              # helper-driven tmux conf + 25 theme palettes (themes.nix)
│   │                      #   + GRADUATION.md (the parallel-socket trial pattern)
│   ├── tmux-helper/       # Go helper binary (status, clipboard, theme, navigate, ...)
│   ├── windows-bridge.nix # Renders Windows-side config (Gpg4win, Claude Code) into
│   │                      #   C:\Users\<winuser> from WSL and reports drift (my.windowsBridge)
│   └── scripts/
│       └── gpg-win-bridge.py  # WSL->Gpg4win Assuan proxy
├── checks/                # The `nix flake check` guard set — one file per concern
│   ├── default.nix        # Merges them; documents the interface a guard file is handed
│   ├── branch-policy.nix  # branch-policy-hook
│   ├── claude-settings.nix  # claude-settings-guards
│   ├── claude-delete-prompt.nix  # claude-delete-prompt
│   ├── claude-home-guard.nix  # claude-home-guard-wired, claude-home-guard-decides
│   ├── mcp-servers.nix    # mcp-servers-deps-from-nix (+ mcp-handshake.py)
│   ├── windows-bridge.nix   # windows-bridge-* (ten checks; see the table)
│   ├── dev-shell.nix      # devshell-stays-light, install-hooks-installs-hooks
│   ├── docker-terminal.nix  # docker-terminal-no-ssh-mount
│   ├── emacs-gate.nix     # ci-emacs-gate, emacs-report-framing
│   ├── lint-tools.nix     # lint-tools-pinned
│   ├── nixos-trial.nix    # nixos-trial-home-is-inert, nixos-trial-system-shares-nothing
│   ├── ollama.nix         # ollama-unit-path-is-store-only,
│   │                      #   ollama-unit-exports-driver-libs,
│   │                      #   ollama-unit-pins-gpu-library,
│   │                      #   kg-recall-hook-probes-before-spending,
│   │                      #   kg-read-hooks-stay-in-budget (+ kg-stalling-backend.py),
│   │                      #   ollama-models-pins-embedder-resident
│   ├── service-binds.nix  # services-bind-loopback-only, services-images-pinned,
│   │                      #   services-on-dedicated-network
│   ├── shell-scripts.nix  # background-jobs-close-fds, devshell-hook-lint
│   ├── switch-safety.nix  # timer-oneshots-keep-old-on-switch
│   └── tmux-helper.nix    # tmux-helper-build, tmux-helper-vet (builds, not guards)
├── secrets/               # Encrypted secrets (safe to commit)
│   ├── secrets.yaml
│   └── README.md          # The key structure, as a commented example
├── lib/                   # Helper functions
│   ├── lint-tools.nix     # the pinned linter set (.#lint-tools) every gate uses
│   ├── docker-image.nix   # Docker image builder (full + slim profiles)
│   ├── docker-test-app.nix
│   ├── docker-network.nix # the `claude-kg` network Qdrant + SearXNG run on, and its ExecStartPre
│   ├── dev-shell.nix      # devShell + hook bootstrap (see "Dev shell and git hooks")
│   ├── dev-shell-hook.sh  # the shellHook — runs on every `cd`, must stay cheap
│   ├── install-hooks.sh   # body of `nix run .#install-hooks`
│   ├── warm-direnv.sh     # post-merge/checkout/rewrite background cache warm
│   ├── link-pc-config.sh  # gives a new worktree its .pre-commit-config.yaml
│   └── pre-commit-hooks.nix  # the hook set handed to git-hooks.nix
└── .github/
    ├── SETUP.md           # CI setup: required secrets, status checks
    ├── dependabot.yml     # Action version bumps
    ├── workflows/         # CI/CD
    │   ├── ci.yml             # Main pipeline
    │   ├── update-flake.yml   # Weekly flake.lock update PRs
    │   └── validate.yml       # NixOS/Darwin validation (manual, weekly, or on flake/hosts changes)
    └── actions/
        └── nix-build-retry/   # composite action: retry a build set on transient
                               #   network failures (eval-darwin, build-home)
```

## Dev shell and git hooks

`.envrc` is `use flake`, so every `cd` into this repo evaluates
`devShells.default`. nix-direnv caches that, but the cache is keyed on
`flake.nix`/`flake.lock` — and `flake.lock` moves every week on its own, via
`update-flake.yml`. Anything the devShell mentions therefore gets re-evaluated,
from scratch, at an interactive prompt, roughly weekly.

Measured on x86_64-linux with a warm store (`nix eval --no-eval-cache`, one run
per line so the figures are comparable — so this is evaluation alone):

| evaluated | time |
| --- | --- |
| `packages.tmux-helper` — the bare flake-load floor | ~8 s |
| `packages.lint-tools` — the linters alone | ~31 s |
| the old `devShells.default` — git-hooks **and** the linters | ~50 s |
| this `devShells.default` | ~7 s |

Read the excess over the floor: the linters are ~22 s and git-hooks ~19 s, and
they overlap. Neither one is *the* cost, so removing only one would have left
about half the problem. `devShells.default` therefore contains **neither**. It
is a bare `mkShell` whose shellHook is plain shell against the filesystem, and
the expensive work lives in an app:

```bash
nix run .#install-hooks     # installs .git/hooks/* and the linter bundle
```

The hooks are still installed automatically — the shellHook runs that app for
you. What changed is *when*:

- **No working `pre-commit` hook** (fresh clone, or a `nix-collect-garbage`
  left it dangling): the shellHook installs it in the **foreground** and the
  prompt waits. A shell that returned fast while leaving commits unlinted would
  be a worse bug than a slow shell.
- **Hooks work but were built against an older `flake.lock`**: refreshed in the
  **background**, lock-guarded so repeated `cd`s cannot stack up copies.

`nix run .#install-hooks` also installs `post-merge`, `post-checkout` and
`post-rewrite` hooks. They do two things: give the worktree a
`.pre-commit-config.yaml` if it has not got one (see below), and refill the
direnv cache in the background, so a `git pull` that moves the lock does not
leave the refill to ambush your next `cd`. They never delay the git command and
print nothing when they work.

The linters are not on `PATH` directly. `install-hooks` materialises
`packages.lint-tools` at `.direnv/lint-tools` (with a GC root) and the
shellHook puts `.direnv/lint-tools/bin` on `PATH`, which is what keeps
`statix`/`alejandra` typeable without the devShell having to evaluate them.

Net effect on the number you actually feel — full cold `direnv export bash`,
interleaved against a worktree of `master` on the same machine, with nix's eval
cache cleared before each run (a real `flake.lock` bump changes the lock's
*content*, which gives the flake a new identity and a cold eval cache;
`touch`ing the lock does not, and measurements that only `touch` it will
cheerfully report 6 s for the unchanged shell):

| | cold | warm |
| --- | --- | --- |
| `master` | 54.8 s, 57.9 s | ~0.5 s |
| this branch | 12.2 s, 10.2 s | ~0.7 s |

This was not a substituter miss: `nix build --dry-run` against an empty store
says the old devShell needs 107 paths fetched (233 MiB) and 2 derivations built
locally, and this one 45 paths (122 MiB) and 1. The caches have it; the cost
was evaluation plus download, so adding caching would not have helped.

### These hooks belong to the clone, not to the branch

`.git/hooks` is shared by every worktree. Installing from any one of them
changes how `git` behaves in **all** of them, including worktrees checked out
at commits that predate this arrangement. That is deliberate and safe, because
nothing in the hooks is branch-specific:

- The warm hooks read `.envrc` and `flake.nix` from whichever worktree fired
  them, so a worktree on an older commit simply gets its own devShell warmed.
  Nothing assumes the split described above.
- They exit 0 having done nothing when there is no `.envrc`, when the directory
  was never `direnv allow`ed, when `nix` is not on `PATH`, and when the
  checkout did not touch `flake.nix`, `flake.lock` or `.envrc`.
- They never delay the git command and print nothing on success.

They are GC-rooted from `.git/hooks/.hm-gcroots/` — the same shared directory
as the hooks themselves. A root under one worktree's `.direnv` would be
shorter-lived than the hook it protects (`direnv prune` or `git worktree
remove` strands it), and a collected script makes every `git checkout` in every
worktree print an exec error. Belt and braces: the hooks test the path before
`exec`ing it, and the devShell notices a collected root and reinstalls.

### A new worktree gets its own `.pre-commit-config.yaml`

`.git/hooks` belongs to the clone, but `.pre-commit-config.yaml` does **not**.
The hook `git-hooks.nix` generates passes a *relative*
`--config=.pre-commit-config.yaml`, which `pre-commit` resolves against the
worktree it was invoked in. So `git worktree add` used to produce a worktree
that the shared `pre-commit` hook fires in and that has no config, and every
commit in it died with:

```
No .pre-commit-config.yaml file was found
- To temporarily silence this, run `PRE_COMMIT_ALLOW_NO_CONFIG=1 git ...`
```

The `post-checkout` hook now links it in at the moment the worktree is created
(`lib/link-pc-config.sh`); the devShell links it too, from the same recorded
path, for the cases `post-checkout` cannot reach. Nothing to do by hand.

**Do not take `pre-commit`'s advice in that message.** Both
`PRE_COMMIT_ALLOW_NO_CONFIG=1` and installing the hook with
`--allow-missing-config` unblock the commit by *skipping every linter*, turning
"this worktree is misconfigured" into "this worktree is not linted", silently. A
blocked commit is recoverable; a quietly unlinted one is not. A `nix flake
check` guard fails the build if the hook is ever installed with
`--allow-missing-config`.

If a worktree ever does end up without one, the fix is:

```bash
nix run .#install-hooks
```

Two consequences worth knowing:

- The config is a JSON file whose every entry is an absolute `/nix/store` path,
  with nothing worktree- or even repo-specific in it, so one copy is shared by
  all worktrees and it is GC-rooted once, in `.git/hooks/.hm-gcroots/`.
- A worktree therefore gets linted by the *installed* hook set, not by its own
  `lib/pre-commit-hooks.nix` — exactly as it already was for the `pre-commit`
  hook itself. Changing the hook set means re-running `install-hooks`; the
  devShell notices on its own, because `lib/pre-commit-hooks.nix` is one of the
  files hashed into the staleness stamp.

`git worktree remove` needs no special handling: the link lives inside the
worktree and goes with it, while the GC root it was made from lives in the
shared git dir and survives.

### `core.hooksPath` is cleared on purpose

Chasing the above turned up a second and worse fault in the same place.
`git-hooks.nix`'s installer finishes by setting `core.hooksPath`, to a value it
deliberately makes *relative* to the working copy it was run from:

```sh
common_dir=$(git rev-parse --path-format=absolute --git-common-dir)
common_dir=${common_dir#$GIT_WC/}                    # "/repo/.git" -> ".git"
git config --local core.hooksPath "$common_dir/hooks"
```

Run from the main checkout, that stores `.git/hooks`. In a **linked worktree**
`.git` is a *file*, not a directory, so `.git/hooks` names nothing — git finds
no hooks there and **every commit in every worktree goes through unlinted, in
silence**. Verified by committing a deliberately misformatted `.nix` file in a
fresh worktree and watching it sail through.

Which of two broken states a clone is in depends only on where `install-hooks`
was last run:

| last run from | `core.hooksPath` | effect in a linked worktree |
| --- | --- | --- |
| the main checkout | `.git/hooks` (relative) | no hooks at all — commits **unlinted**, silently |
| a linked worktree | `/abs/path/.git/hooks` | hooks run — commits **refused**, no config |

`install-hooks` therefore unsets `core.hooksPath` after the upstream installer
has set it. With the config absent, git resolves hooks against the common git
dir by itself, correctly, from the main checkout and from every worktree — and
unlike an absolute value that keeps working if the clone is ever moved. Nothing
is lost: the upstream installer already unsets any pre-existing value before it
runs, because `pre-commit` refuses to install while `core.hooksPath` is set.

The three scripts that need the hooks directory (`install-hooks.sh`,
`link-pc-config.sh`, `dev-shell-hook.sh`) fall back to
`--git-common-dir` + `/hooks`, because `git rev-parse --path-format=absolute
--git-path hooks` *fatals* in a linked worktree while the relative config is
still in place — the state of every clone that has not re-run `install-hooks`
yet. Guards `(g2)` and `(g3)` in `install-hooks-installs-hooks` hold both
halves in place.

To back the whole thing out — the `pre-commit` hook is left alone, since it
predates this and removing it would stop linting commits:

```bash
nix run .#install-hooks -- --uninstall
```

If any of this looks wrong, `nix run .#install-hooks` is always safe to re-run;
the background job's output is in `.git/hooks/.hm-install-hooks.log`. Four
`nix flake check` guards keep the arrangement honest — `devshell-stays-light`,
`install-hooks-installs-hooks`, `background-jobs-close-fds` and
`devshell-hook-lint`.

## Supported Systems

- `x86_64-linux` (Debian, Ubuntu, NixOS, WSL)
- `aarch64-linux` (Raspberry Pi, ARM servers)
- `x86_64-darwin` (Intel Mac) — **pinned, and expiring 2026-12-31.** nixpkgs
  drops this platform then, so `flake.nix` holds it on a separate
  `nixpkgs-26.05-darwin` input with its own home-manager. It gets a bare
  devShell: no git hooks, and no `install-hooks` app. Treat it as a machine
  being kept alive, not a supported target.
- `aarch64-darwin` (Apple Silicon Mac)

## New Machine Setup

**Step 0 — install Nix** (bootstrap checks for it and prints this command if missing):

```bash
curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix | sh -s -- install
```

Note: bootstrap needs `sudo` once to add your user to Nix `trusted-users` in `/etc/nix/nix.conf` (required for cachix; it warns and asks for confirmation first).

### Option 1: Same age key (share secrets across machines)

```bash
# 1. Run bootstrap
curl -fsSL https://raw.githubusercontent.com/.../bootstrap.sh | bash

# 2. When prompted for sops setup, paste your existing age key
# (copy from ~/.config/sops/age/keys.txt on existing machine)

# 3. Done! Secrets will decrypt automatically
```

### Option 2: New age key (per-machine keys)

```bash
# 1. On new machine: run bootstrap, choose to generate new key
curl -fsSL https://raw.githubusercontent.com/.../bootstrap.sh | bash

# 2. Bootstrap will show your public key (age1...)

# 3. On existing machine with secrets:
cd ~/.config/home-manager
emt .sops.yaml  # Add new public key
sops updatekeys secrets/secrets.yaml
git add -A && git commit -m "feat(sops): add <machine> key" && git push

# 4. On new machine:
cd ~/.config/home-manager
git pull
hms
```

## NixOS-WSL trial

`nixosConfigurations.nixos` (hostname `nixos`) is built to be installed as a
**second** WSL distro beside Debian. Nothing about it replaces Debian.

All WSL2 distros share one kernel and one network namespace, so a service
running in both is a conflict, not a copy. The trial therefore leaves out
everything Debian already does:

| Half | Defined in | What is off |
|---|---|---|
| System | `hosts/wsl/`, `hosts/common/` | sshd, tailscale, avahi, cloudflared; also `systemd-sysctl`, which would change kernel settings Debian runs under. All but cloudflared sit behind `my.cutover.enable` in `hosts/wsl/cutover.nix` |
| Home, `gfoster@nixos` | `home/hosts/wsl-nixos-trial.nix` (imports `wsl.nix`) | Qdrant/claude-kg, Ollama, SearXNG, the Emacs daemon, the GPG bridge, bench-refresh, the Windows bridge, the Orrery MCP server, the ScottApp agents, sops |

`nixos-trial-home-is-inert` and `nixos-trial-system-shares-nothing` (see
[Regression guards](#regression-guards)) keep it that way.

### Installing

In Debian, build the image. The builder needs root and writes a `.wsl` file:

```bash
nix build ~/.config/home-manager#nixosConfigurations.nixos.config.system.build.tarballBuilder -o /tmp/nixos-tarball
mkdir -p /mnt/c/WSL
sudo /tmp/nixos-tarball/bin/nixos-wsl-tarball-builder /mnt/c/WSL/nixos.wsl
```

In PowerShell, import it under its own name. This leaves Debian, and which
distro is the default, alone:

```powershell
wsl --import NixOS C:\WSL\NixOS C:\WSL\nixos.wsl
wsl -l -v          # Debian still has the *
wsl -d NixOS
```

In NixOS, install the home profile:

```bash
nix shell nixpkgs#git -c git clone https://github.com/brona90/home-manager ~/.config/home-manager
nix build ~/.config/home-manager#home-gfoster-nixos -o /tmp/home
HOME_MANAGER_BACKUP_EXT=backup /tmp/home/activate
```

From then on `hms` and `nrs` work as they do elsewhere: `hms` there switches to
`gfoster@nixos`, and `nrs` finds the system by hostname. Three things to know:

- **Do not run `bootstrap.sh` there.** It picks a configuration by system, which
  is Debian's, services and all.
- **Do not run `nixos-rebuild` without `--flake`.** The image carries a stock
  `/etc/nixos/configuration.nix` that is not this configuration.
- **Signed commits fail there** until a signing key is reachable; the GPG bridge
  to the YubiKey is one of the things left with Debian.

Old versions clean themselves up: once a day `nh clean` keeps the newest 3
generations of every profile (system, home-manager, `nix profile`) and collects
the rest, so a rollback reaches back three at most. `systemctl start nh-clean`
runs it now.

For Docker, turn on the distro under Docker Desktop's Settings > Resources > WSL
integration. To undo the whole trial: `wsl --unregister NixOS`, which deletes
that distro's disk.

### Its own age key

The trial has no secrets: `my.sops.enable` is off, because sops-nix fails the
switch when it cannot decrypt. NixOS gets a key of its own rather than a copy of
Debian's, so that either can be retired alone:

1. In NixOS: `nix shell nixpkgs#age -c age-keygen -o ~/.config/sops/age/keys.txt`
   (create the directory first, mode 700).
2. In Debian: add the printed public key to `.sops.yaml`, under `keys:` **and**
   in `creation_rules`, then `sops updatekeys secrets/secrets.yaml`. The
   `gfoster_wsl_nix` recipient already there belongs to an earlier install; do
   not reuse it.
3. Delete the `sops.enable` line from `home/hosts/wsl-nixos-trial.nix` and add
   what it brings back to the allowlists in `checks/nixos-trial.nix`:
   `sops-nix.service`, and the `sops-nix`, `createSshDir` and `importGpgKey`
   activation steps.

### Cutover, when Debian is retired

1. Stop Debian's services, then copy what only it holds (the Qdrant data above
   all).
2. Set `users.users.<user>.openssh.authorizedKeys.keys` and
   `my.cutover.enable = true` in `hosts/wsl/configuration.nix`: sshd on 2222
   (keys only, no root), tailscale, avahi, and NixOS's sysctl defaults.
   NixOS-WSL masks the NixOS firewall, so what may reach port 2222 is decided
   by Windows' firewall.
3. Point `namedHosts.nixos` in `config.nix` at `wsl`, delete
   `wsl-nixos-trial.nix`, and retire the two trial guards.
4. Set `my.claudeKg.dockerBin` and `my.searxng.dockerBin` if `docker` is not at
   their default, `/usr/bin/docker`.
5. Run cloudflared from a token file decrypted by sops. Its tunnel IDs and
   hostnames stay out of this repository, which is public.

## Emacs

One Emacs, hand-built: `pkgs.emacs` 30.2 on every platform, an explicit package
list in Nix, and a config that is a set of `.el` files rather than a
distribution. It replaced Doom Emacs after running beside it on a second socket
for four gated phases. The reasoning — every place it deliberately does
something other than the obvious thing — is in
[`modules/emacs/vanilla/DESIGN.md`](modules/emacs/vanilla/DESIGN.md).

| | |
|---|---|
| Built by | `modules/emacs/vanilla/package.nix` (`pkgs.emacs` 30.2) |
| Config lives in | `modules/emacs/vanilla/config/` → linked to `~/.config/emacs` |
| systemd user unit | `emacs` (launchd agent on darwin) |
| Server socket | `$XDG_RUNTIME_DIR/emacs/server` — **the default** |
| Reach it | `em`, `emt`, bare `emacsclient` |
| Restarted by `hms`? | **No** (`X-RestartIfChanged = false`) |
| Try a build without `hms` | `nix run .#emacs-vanilla` |
| Theme | `gruvbox-dark-medium` (upstream `gruvbox-theme`) |
| Gate | `bash modules/emacs/vanilla/verify.sh` |

Only one Emacs package is ever on `PATH`, and that is enforced rather than
assumed: `home.path` is a `buildEnv` with collisions fatal, so a second one is a
hard build failure on `bin/emacs`, `bin/emacsclient`, `bin/ctags` and
`emacs.desktop`. A bare `emacs` or `emacsclient` is therefore unambiguous.

`my.emacs.package` is what every consumer reads — `em`/`emt`, `EDITOR`/`VISUAL`,
`emacs-doctor`, the `emacs` MCP server, and `modules/orrery-mcp/default.nix` (which uses
it only for `emacs -Q --batch`, where any Emacs would do, to avoid pulling a
second one into the closure). There used to be a `my.emacs.flavor` enum and a
read-only `primaryPackage` resolving it; both went with Doom rather than being
left as an enum with one value. Each of those three call sites carries a note
saying what it would have to do if a second Emacs ever came back.

### `EMACS_SOCKET_NAME`, and why the unit sets it

The `emacs` unit exports `EMACS_SOCKET_NAME=%t/emacs/server`. This is the
mechanism by which a Claude Code session running in a vterm **inside** the
daemon fires its hooks at **that** daemon: Emacs never exports the variable to
its subprocesses — it is read by the `emacsclient` *binary* and by nothing
inside Emacs — so a hook inherits it only because the unit put it there.
`modules/claude-code.nix` runs its hooks as

```sh
emacsclient ${EMACS_SOCKET_NAME:+-s "$EMACS_SOCKET_NAME"} --eval ...
```

With one Emacs the unset fallback is already correct — a bare `emacsclient`
resolves to the only one on `PATH`. The line is set **explicitly anyway**, and
that is the whole argument for it: the fallback stops being correct the moment
anything puts `EMACS_SOCKET_NAME` into the systemd *user manager's*
environment, because units inherit that. One `systemctl --user
import-environment` from a shell where it had been exported by hand is enough,
and it persists until the manager restarts. A unit-level `Environment=`
overrides the inherited environment, so this makes the right answer a guarantee
rather than a coincidence.

`%t` is `$XDG_RUNTIME_DIR`, expanded by systemd when the unit loads, so the
value is an absolute path and does not depend on the hook process having
`XDG_RUNTIME_DIR` set.

### What it does

Each row is one file under `config/lisp/`, and each has a section in
[DESIGN.md](modules/emacs/vanilla/DESIGN.md) recording what it deliberately does
**not** do — the omissions are the part worth reading, because every one of them
is a decision rather than a gap.

| | |
|---|---|
| **Editing** | evil-mode, an `SPC` leader with 23 named prefixes and ~235 named keys, which-key (built into Emacs 30), vertico/consult/marginalia/orderless/embark completion, magit + forge + diff-hl, vundo, avy, envrc, ws-butler |
| **Languages** (`my-lang.el`) | 21 file types. Every one that has a tree-sitter mode in Emacs 30.2 gets a live parser; 17 grammars come from Nix as an explicit list, and five are deliberately absent because no `-ts-mode` exists for them (markdown, LaTeX, Common Lisp, elisp, Fortran are font-lock modes and a grammar would only grow the closure) |
| **LSP** (`my-lang.el`) | eglot, hooked into **17** modes — exactly the ones whose server is actually installed. C, C++, CMake, Fortran and LaTeX get a working major mode and no eglot hook, because a hook with no server behind it logs a failed connection on every `find-file` and teaches you to ignore eglot errors. Three explicit contacts: `taplo` for TOML, a pin to `pyright-langserver` for Python (pyright *and* ruff are installed, so eglot otherwise picks one silently), and `nil` for `nix-ts-mode` |
| **Claude Code** (`my-claude.el`, `claude-diff.el`) | the `claude-code` package on `SPC l` — four session keys and seven diff-review keys. `claude-diff.el` is the two-way review integration: a `modules/claude-code.nix` PermissionRequest hook `emacsclient --eval`s into the daemon and Emacs shows the proposed edit as a real diff you accept or reject. It is required **eagerly**, because `--eval` cannot autoload a function that has no stub |
| **LilyPond** (`my-lilypond.el`) | `.ly`/`.ily` through a casing shim (2.26 renamed `LilyPond-mode` to `lilypond-mode`), a **flymake** backend for lilypond's diagnostics, and async build-on-save that re-renders the PDF. The backend is registered and flymake is deliberately left **off**, so the default is one lilypond process per save rather than two |
| **Org** (`my-org.el`) | agenda, capture, refile, and org-gcal against three calendars with a 30-minute background fetch — see below |
| **Popups** (`my-popups.el`) | `*Help*`, `*Apropos*`, `*eldoc*`, `*info*`, flymake diagnostics, `*Messages*`, `*Warnings*` and `*compilation*` in **one** bottom side window, toggled with `SPC ~`. ~60 lines of `window-sides-slots` and `display-buffer-alist` and **zero packages**; `popper` and `shackle` were both evaluated and rejected |
| **Secrets** (`my-secrets.el`) | the org-gcal OAuth token store, and the argument for why it is a plain `0600` file |

The gate exercises all of it in a **real daemon** — not `emacs --batch`, which
does not load `init.el` at all. It walks the actual leader keymap and asserts
every command it reaches is `fboundp`, opens one real sample file per language
and checks the mode and parser, runs a real `lilypond` over four files and
checks the diagnostics, and displays real buffers on the daemon's frame to
measure the window rules. It has caught real bugs three phases running.

### Configuration Files

| File | Purpose |
|------|---------|
| `modules/emacs/vanilla/package.nix` | The explicit package list, and the derivation that assembles the config |
| `modules/emacs/vanilla/config/early-init.el` | Pre-UI setup; redirects every writable path (`eln-cache`, `custom.el`, auto-save, `recentf`, `transient`) out of `user-emacs-directory` |
| `modules/emacs/vanilla/config/init.el` | Main configuration: UI, theme, completion, evil |
| `modules/emacs/vanilla/config/lisp/*.el` | `my-bindings.el` (the `SPC` leader), `my-lang.el`, `my-org.el`, `my-claude.el`, `claude-diff.el`, `my-lilypond.el`, `my-popups.el`, `my-secrets.el` |
| `lisp/my-nix-paths.el` | **Generated**, not a source file. `package.nix` writes it at build time with the store paths Emacs needs (lilypond and its site-lisp, and friends) and copies it into the config derivation. It is not in git and it is not under `config/lisp/` — do not go looking for it, and do not add it. Changing what it contains means editing the `nixPaths` binding in `package.nix` |
| `modules/emacs/vanilla/verify.sh` + `verify.el` | The gate: lints by exit code, builds, then asks a **real daemon** |
| `modules/emacs/vanilla/DESIGN.md` | Why each of the above does what it does |

`~/.config/emacs/` is an **output**, not a source: `xdg.configFile."emacs"` links
the tree there (`recursive = true`, so real directories are created and Emacs
can still write `custom.el`, `eln-cache/` and friends while every `.el` stays
store-managed). Editing files there is lost on the next `hms` — with one escape
hatch: `my.emacs.manageConfig = false` stops linking and hands the directory to
a working copy, for iterating on `init.el` without an `hms` per keystroke.

### Applying Changes

There is nothing to sync. Every change requires a Home Manager rebuild, and the
daemon is deliberately **not** restarted by it:

```bash
hms

# X-RestartIfChanged = false, so a rebuild can never eat unsaved buffers.
# Pick the new config up explicitly, when you are ready to lose the session:
systemctl --user restart emacs      # Linux with systemd
# Or manually:
emacsclient -e '(kill-emacs)'
em                                  # this restarts the daemon
```

Before pushing a config change, run the gate. It is the only thing that catches
this config's characteristic failure — `package-enable-at-startup` is nil, so a
key can be bound, show a name in the which-key popup, and be **void** when
pressed:

```bash
bash modules/emacs/vanilla/verify.sh
```

### Adding Packages

There is no `package!` and nothing imperative. The package list is an
**explicit, hand-maintained list** in `modules/emacs/vanilla/package.nix`:

```nix
withPkgs = baseEmacs.pkgs.withPackages (epkgs:
  with epkgs; [
    some-package
  ]);
```

Nothing parses the elisp to discover packages: `emacsWithPackagesFromUsePackage`
cannot handle the unicode box-drawing rules this config uses, and a silent
mis-parse is worse than a list someone has to remember to update.

> **The reachability rule — the trap that once shipped six broken keys.**
> Putting a package in that list makes it *available*; it does not make it
> *load*. If its `use-package` form has no autoload keyword — `:commands`,
> `:hook`, `:mode`, `:bind`, `:after` — and no `:demand t`, the package is
> **absent at runtime, not lazily loaded**: none of its commands are ever
> autoloaded, and calling one fails with `void-function`. Bindings that point at
> such a command look perfectly correct in the source. Add the package *and* a
> keyword that makes it reachable, then actually invoke it once.

Then rebuild: `hms`, and run the gate.

**There is no module system**, and that is the point — no flag list to
uncomment. A feature exists only if some file under `config/lisp/` configures it
*and* `package.nix` provides the package, and those two halves are always edited
together.

### Keybindings — the `SPC` leader

evil-mode with an `SPC` leader and a discoverable menu
(`config/lisp/my-bindings.el`): 23 named prefixes and roughly 235 named leader
keys, each showing a human-readable name in the which-key popup — which-key is
built into Emacs 30, so no package is involved.

Two keys worth knowing that are not obvious from the menu:

- **`SPC ~`** — `window-toggle-side-windows`, hide/restore the bottom popup.
  It is one built-in command doing the job of Doom's `+popup/toggle` *and*
  `+popup/restore`, and it round-trips: press it twice and the popup comes back
  where it was, with its mode line still suppressed. (That second half is
  tested, because it was once broken —
  `window-state-get`/`window-state-put` copy a window parameter only if it is
  named in `window-persistent-parameters`, and `mode-line-format` is not there
  by default.)
- **`SPC t f`** — toggle flymake in the current buffer. It is off everywhere by
  default except where eglot turns it on: the LilyPond backend is *registered*
  but not *enabled*, so the default is one lilypond process per save (the
  build, which produces the PDF) rather than two.

The keys follow **Doom's**, because that is where the muscle memory came from,
with about ten **deliberate divergences** — keys where Doom's command does not
exist outside Doom, so the key is kept but the behaviour differs (`SPC c e`,
`SPC c d`, `SPC f D`, `SPC s l`, `SPC m r` and friends). The divergence table
lives in
[`modules/emacs/vanilla/DESIGN.md`](modules/emacs/vanilla/DESIGN.md)
("Deliberate differences from Doom — bindings") and is deliberately not copied
here, so the two cannot drift apart.

### Why This Approach?

Doom Emacs, which this replaced, was already built reproducibly through
nix-doom-emacs-unstraightened rather than through an imperative `doom sync`. The
hand-built config keeps that property by a shorter route: its packages come from
the Emacs package set of the nixpkgs pinned in `flake.lock`
(`baseEmacs.pkgs.withPackages`), named in one explicit list in `package.nix`.
All packages pinned in `flake.lock`, reproducible across machines, no network
access after the build, rollback via previous generations — and no distribution
between the config and Emacs.

Nothing parses the elisp to discover packages, deliberately:
`emacsWithPackagesFromUsePackage` cannot handle the unicode box-drawing rules
this config uses, and a silent mis-parse is worse than a list someone has to
remember to update. That is what the gate is for.

### Org Agenda & Google Calendar (org-gcal)

The org config wires up an agenda + capture workflow and two-way Google
Calendar sync. Agenda files (`inbox.org`, `todo.org`, `projects.org`, and the
`gcal*.org` calendars) live in `~/org/`; capture templates (`SPC X`) drop todos,
notes, and calendar events into the right file, and the TODO lifecycle is
`TODO → NEXT → WAIT → DONE/CANCELLED`. It lives in `config/lisp/my-org.el`.

[`org-gcal`](https://github.com/kidd/org-gcal.el) syncs those `gcal*.org` files
against Google Calendar, from sops-managed OAuth credentials (never in the
repo): `org_gcal/client_id` and `org_gcal/client_secret` are decrypted to
`~/.config/sops-nix/secrets/` on `hms`.

It fetches **in the background**, 90 seconds after the daemon starts and then
every 30 minutes, and an around-advice saves the buffers afterwards — org-gcal
populates them and never writes them, which is what once made a calendar look
like it was not syncing at all. `SPC m G s/f/p` are sync, fetch and post-at-point
by hand.

> That timer was absent for the whole period when a second Emacs ran beside
> Doom, because two daemons on it would write `~/org/gcal*.org` underneath each
> other. One Emacs means one writer. The rule did not disappear, it moved: the
> config gate (`verify.sh`) starts a *third* real daemon, so `my-org.el` sets
> `my/org-gcal-fetch-inhibit` from the environment variable the gate exports,
> and the gate asserts both that the timer exists and that the inhibit is on.

**The OAuth token store is a plain `0600` file**,
`~/.local/state/emacs/oauth2-auto.eld` — not a GPG-encrypted plstore. That is
deliberate and argued at length in
`modules/emacs/vanilla/config/lisp/my-secrets.el`. Doom's store was encrypted to
a dedicated key whose *passphrase-less private half* sat at `0600` on the same
disk, so the encryption was never adding protection over the file mode — and it
cost a certify-capable, always-unlocked key sitting ultimately trusted in the
keyring. Encrypting to the YubiKey key instead is not available while the fetch
has to run unattended; that trade-off is real and was made knowingly, and it is
why the fetch is allowed to be a background timer at all.

That key (`org_gcal/gpg_private_key`) is no longer decrypted or imported by
activation. Deleting it from the keyring and from `secrets.yaml` is manual —
see [`modules/emacs/RETIRING-DOOM.md`](modules/emacs/RETIRING-DOOM.md).

First-time setup (once):

1. Create a Google Cloud OAuth client (type "Desktop app") with the Calendar
   API enabled; add your Google account as a Test user.
2. Store the credentials in sops:
   ```bash
   sops set secrets/secrets.yaml '["org_gcal"]["client_id"]'     '"...id..."'
   sops set secrets/secrets.yaml '["org_gcal"]["client_secret"]' '"...secret..."'
   ```
3. `hms`, then in Emacs run `M-x org-gcal-sync` and complete the browser auth
   once.

`M-x my/oauth2-import-from-plstore` imports a refresh token from a legacy GPG
plstore instead of redoing the browser flow. It was the migration path off
Doom's store; it is kept only as a recovery route, and it stops working once
the passphrase-less key leaves the keyring.

### Troubleshooting Emacs

One user unit, `emacs`, owning `%t/emacs/server`.

```bash
# Check if the daemon is running
systemctl --user status emacs

# View daemon logs
journalctl --user -u emacs -f

# Force restart (this DOES lose unsaved buffers — hms never does it for you)
systemctl --user restart emacs

# Is it actually answering?
emacsclient -e '(emacs-version)'
ls -l "$XDG_RUNTIME_DIR/emacs/"

# Run emacs without a daemon (for debugging)
emacs --debug-init
nix run .#emacs-vanilla           # throwaway foreground build, no daemon,
                                  # no hms, no socket — cannot collide with
                                  # the running one

# Check what packages are installed
nix path-info -rsh $(which emacs) | sort -hk2 | tail -20
```

A leftover `emacs-doom` unit from a generation before Doom was retired is
disabled with `systemctl --user disable --now emacs-doom`; see
[`modules/emacs/RETIRING-DOOM.md`](modules/emacs/RETIRING-DOOM.md).

#### `emacs-doctor` — daemon health & recovery

The daemon is owned by the `emacs` systemd **user** unit, and `emacs-doctor`
diagnoses it (it follows `my.emacs.package` and the default socket). The
failure mode to know about: a stray standalone `emacs --daemon` can grab the
server socket, the managed `--fg-daemon` can then never bind it, and
`Restart=on-failure` relaunches it forever —
pegging a CPU core and making both Emacs *and* every other GUI app feel slow (CPU
starvation, not graphics). Tell-tale: `NRestarts` climbing and `ActiveState=activating`
that never reaches `active`.

`emacs-doctor` (Linux only) inspects and recovers this:

```bash
emacs-doctor status        # daemon state + orphan/socket-squat detection,
                           # plus WSL load, top CPU, GPU/GL health
emacs-doctor reset         # recover to ONE clean systemd-managed daemon.
                           # Refuses if any buffer is unsaved (see below).
emacs-doctor reset --force # same, but discard unsaved changes
emacs-doctor gui-probe -- emacsclient -c   # time a real app's launch→first window
emacs-doctor gui-probe     # no cmd: xeyes X11 round-trip floor + load average
emacs-doctor watch [secs]  # re-run status on an interval (default 5s)
```

GUI launch time on WSL is dominated by system load and one-time per-session
costs (cold fontconfig/GL/GStreamer plugin caches, D-Bus service activation), so
`gui-probe` reports the load average and, given a real command, measures its
actual launch→first-window time rather than a trivial `xeyes` client (which skips
all the toolkit init that makes real apps slow).

`reset` will **not** discard unsaved work — if any file buffer is modified it lists them
and aborts (use `--force` to override). It stops the service, kills orphan daemons,
clears the primary's stale socket (`$XDG_RUNTIME_DIR/emacs/server`), `reset-failed`s,
and starts a single clean daemon.

Every clean-up here names **exactly one file**: the unit's `ExecStartPre` is
`rm -f %t/emacs/server`, never `rm -rf %t/emacs`. That rule was written when
two daemons shared the directory and a recursive remove would have deleted the
other one's *live* socket; there is one daemon again, but `%t/emacs/` is also
where emacsclient keeps per-frame state, and a recursive remove in an
`ExecStartPre` is never the smaller change it looks like.

The safeguards in `modules/emacs/default.nix` prevent the deadlock forming:
`em`/`emt` start the *managed* unit (`systemctl --user start emacs`) rather
than spawning a competing `emacs --daemon`, the unit clears its own stale
socket on `ExecStartPre`, and `StartLimitBurst` bounds the restart loop so a
real failure surfaces as a stopped service instead of a silent CPU drain.

## Secrets Management

Uses [sops-nix](https://github.com/Mic92/sops-nix) with age encryption.

### Current secrets

- `github_token` - GitHub API token
- `dockerhub_token` - Docker Hub token
- `cachix_token` - Cachix auth token (for pushing to the binary cache)
- `flake_update_token` - GitHub fine-grained PAT so weekly flake-update PRs trigger CI and auto-merge (see [.github/SETUP.md](.github/SETUP.md))
- `porkbun/api_key` - Porkbun DNS API key
- `porkbun/secret_key` - Porkbun DNS API secret key
- `ssh/id_rsa` - SSH private key (synced to `~/.ssh/id_rsa`)
- `ssh/id_rsa_pub` - SSH public key
- `gpg/private_key` - GPG private key (for commit signing)
- `gpg/public_key` - GPG public key
- `org_gcal/client_id` - Google OAuth client id for org-gcal calendar sync
- `org_gcal/client_secret` - Google OAuth client secret for org-gcal
- `cloudflare/orrery_token` - Pages + DNS + Access on the fosterthecode.com zone (CI uses it)
- `cloudflare/tunnel_token` - Cloudflare Tunnel:Edit only — provisions the warealien tunnel
- `org_gcal/gpg_private_key` - **retired, and nothing reads it.** It was a passphrase-less GPG key encrypting Doom's org-gcal OAuth token store for a prompt-free decrypt. Activation no longer decrypts or imports it; the token store is a plain `0600` file (see [Emacs](#emacs)). Removing it from this file needs `sops unset` and deleting it from each keyring is manual — see [`modules/emacs/RETIRING-DOOM.md`](modules/emacs/RETIRING-DOOM.md).

### Edit secrets

```bash
sops secrets/secrets.yaml
```

### Security

- **Safe to commit:** `secrets/secrets.yaml` (encrypted), `.sops.yaml` (public keys)
- **Never commit:** `~/.config/sops/age/keys.txt` (private key)

## GPG Commit Signing

Commits are automatically signed with GPG when `my.git.signing.enable = true` (default).

The signing key is configured in `config.nix`:

```nix
git = {
  userName = "Your Name";
  userEmail = "your@email.com";
  signingKey = "YOUR_GPG_KEY_ID";  # Used by modules/git.nix
};
```

### Setup GPG key for GitHub

After `hms`, your GPG key is imported. To add it to GitHub:

```bash
# Copy public key to clipboard
gpg --armor --export YOUR_KEY_ID | pbcopy  # macOS
gpg --armor --export YOUR_KEY_ID | xclip   # Linux

# Find your key ID
gpg --list-secret-keys --keyid-format=long
```

Then: **GitHub → Settings → SSH and GPG keys → New GPG key** → paste.

### Verify signing works

```bash
# Check git config
git config --list | grep -E '(sign|gpg)'

# Test signing
echo "test" | gpg --clearsign

# View signature on commits
git log --show-signature -1
```

### WSL + YubiKey (forwardToWindows)

If you use a YubiKey for signing in WSL and don't want to use `usbipd` to pass the USB device through, enable the Windows Gpg4win bridge:

```nix
my.gpg = {
  enable = true;
  forwardToWindows = true;
};
```

**Requirements:**
- [Gpg4win](https://www.gpg4win.org/) installed on Windows with your key imported
- YubiKey inserted in a Windows USB port (not passed through to WSL)

**How it works:** A Python bridge (`gpg-win-bridge`) runs as a systemd user service. It owns the WSL `gpg-agent` socket and proxies Assuan protocol traffic to the Windows Gpg4win agent over TCP. Card detection uses `SCD SERIALNO` — when the YubiKey is absent the bridge falls back to a local software key (prompts for passphrase in the terminal or Emacs minibuffer).

**Signing flow:**
- Card present → Windows PIN dialog + YubiKey touch → signed
- Card absent → passphrase prompt (loopback pinentry) → signed

```bash
# Reset the bridge after reinserting the YubiKey
gpg-restart

# Watch bridge logs
journalctl --user -u gpg-win-bridge -f
```

### Troubleshooting GPG

If signing fails:

```bash
# Restart gpg-agent (standard setup)
gpgconf --kill all

# Reset the Windows bridge (forwardToWindows setup)
gpg-restart

# Set TTY (should be automatic after hms)
export GPG_TTY=$(tty)
```

## Flake Updates

```bash
# Update all inputs (weekly/monthly)
nfu
nix flake check
hms
git add flake.lock
git commit -m "chore: update flake inputs"
git push

# Update single input
nix flake update <n>
```

## CI Pipeline

```
ci.yml (push + PRs):
lint (statix, deadnix, alejandra --check, shellcheck, actionlint — all from
  │   .#lint-tools, this flake's own pinned nixpkgs, never the runner registry)
  ├─> check (ubuntu: nix flake check --all-systems + dry-run eval of Linux)
  └─> eval-darwin (ubuntu-latest: dry-run eval of all 3 Darwin home configs,
      │            named explicitly from config.nix)
      └─[+check]─> build-home (ALWAYS runs; the MATRIX is what varies —
                     │         PRs build x86_64-linux only, pushes add
                     │         2× aarch64-darwin. Pushes to Cachix.
                     │         Also runs the Emacs gate, verify.sh)
                     └─> docker-build (build → load → smoke test → push if DOCKERHUB_TOKEN)
                           └─> docker-test (registry pull verification of the pushed image)

validate.yml (manual, weekly, or on hosts/**, flake.nix, flake.lock changes):
nixos (NixOS system build)    darwin (aarch64-darwin home config build)
```

Note: `nix flake check --all-systems` **is** used. It was not while the Doom Emacs setup was in the flake — that used import-from-derivation with `allowSubstitutes = false`, so evaluating a Darwin config required *building* Darwin derivations. It was restored after verifying it exits 0, not on the assumption that it would. It covers the Darwin home configurations indirectly but really: `flake check` does not know about `homeConfigurations`, but `perUserPackages` mirrors each into `packages.<system>.home-<username>` and those are walked. `eval-darwin` is kept, but not for the reason it was created. It was on `macos-14` because the Doom IFD meant evaluating a Darwin config required *building* Darwin derivations; with Doom gone, a Linux runner resolves the full `--dry-run` build plan against the substituters (verified: exit 0, a 1021-line plan). It stays because `--all-systems` covers Darwin only **incidentally** — through the `perUserPackages` mirroring — so gating or renaming that mirroring would make Darwin coverage vanish silently and all green, whereas `eval-darwin` names the three configs outright.

`build-home` deliberately has **no job-level `if`**. It used to, and it
therefore reported "skipping" on every pull request — so nothing in CI built the
Linux closure before merge, and a local `nix build` was the only thing between a
broken home configuration and master (observed on PR #14). A `jobs.<id>.if`
cannot see the matrix context, so it can only skip the whole job; the
event-dependence lives in the matrix instead. The `ci-emacs-gate` check below
guards exactly that.

The CI is fork-friendly - lint and check always run, push operations only run if secrets are configured.

### Regression guards

`nix flake check` builds these. Each one encodes a bug that already happened, so
none of them is a style preference — if one fails, read what it caught rather
than relaxing it. The thirty-seven guards below are defined on `x86_64-linux` only,
because the content they guard is identical across systems; the two
tmux-helper builds run on every system.

Keep this table complete. `checks/default.nix` warns that guard names are
load-bearing because this file, `.github/SETUP.md` and the `nix-home-manager`
skill all name them in prose — that warning anticipated a rename, but the table
fell out of date by ADDITION instead: it said "nine" and listed nine while
twelve were defined, having silently missed the two `claude-home-guard` rows and
`windows-bridge-attribution`. It then happened again: "seventeen" over
twenty-one rows while twenty-three were defined, missing
`mcp-servers-deps-from-nix` and `windows-bridge-profile-bins-exist`. Adding a
check means adding its row — and the count. `nix eval --json
.#checks.x86_64-linux --apply builtins.attrNames` is the list to compare against.

They live in `checks/`, one file per concern, so that two branches touching two
different guards do not conflict by construction — which is what a single
attrset in `flake.nix` guaranteed. `checks/default.nix` merges them and
documents the whole interface a guard file is handed.

| Check | What it refuses to let back in |
|---|---|
| `claude-settings-guards` | Claude Code attributing itself in commits/PRs (`attribution` must be `{commit: "", pr: ""}`), and `mcp__emacs__emacs_eval` being auto-allowed — arbitrary elisp is arbitrary shell |
| `claude-delete-prompt` | Claude Code deleting without asking. On 2026-12-31 an agent deleted files it had only been asked about; `deletePromptRules` in `modules/claude-code.nix` now puts the delete commands of both shells (`rm`, `rmdir`, `unlink`, `shred`, `find -delete`, `find -exec rm`, `git clean`; `Remove-Item` and its aliases, `Clear-Content`, `Clear-RecycleBin`) under `permissions.ask`. Fails if either the WSL `settings.json` or the Windows fragment loses one of those rules, if either gains an `allow` rule for `rm` / `Remove-Item`, or if the Windows fragment claims any key under `permissions` other than `ask` — the bridge merge replaces arrays, so a claimed `allow` would wipe the rules approved on that machine |
| `docker-terminal-no-ssh-mount` | `~/.ssh` being bind-mounted into a container. It holds the sops-decrypted private key; SSH into containers is agent-forwarding only |
| `ci-emacs-gate` | (a) `build-home` regaining a job-level `if`, (b) no step running `modules/emacs/vanilla/verify.sh`, (c) anything in `ci.yml` running `emacs --batch` — batch does not load `init.el`, so a batch check reports success having loaded nothing |
| `emacs-report-framing` | Captured text being able to write the gate report's own framing. Every section of `verify.el` interpolates something read out of the running Emacs — leader-map command symbols, `*Messages*` lines, lilypond's stderr — and a newline inside any of it used to land the rest at column 0 in the gate's voice, so a run ending `=== FAIL` could also carry a `=== PASS` line. Runs the real report writer over text shaped like the framing and requires exactly one column-0 banner |
| `lint-tools-pinned` | A linter resolved through `nixpkgs#` (that is the *runner's* registry, not this flake) in either the CI lint job or `verify.sh`, and `--impure` reappearing in `verify.sh` |
| `devshell-stays-light` | The git-hooks.nix installer or the linters getting back onto the `cd` path. That was ~56s of evaluation on every `cd` into the repo after a lock bump — and the lock bumps weekly, unattended |
| `install-hooks-installs-hooks` | The counterweight to the above: `nix run .#install-hooks` must really run the upstream installer and must not stamp success it did not achieve |
| `background-jobs-close-fds` | A background job in the dev-shell hooks that does not close inherited descriptors. direnv hands `.envrc` a pipe on FD 3 and reads it to EOF, so a child holding FD 3 blocks the caller — measured at 9364ms versus 713ms. `nohup`, `setsid` and double-forking all made no difference |
| `devshell-hook-lint` | A shell syntax error in `lib/dev-shell-hook.sh`, `lib/install-hooks.sh` or `lib/warm-direnv.sh`. `mkShell` never lints the `shellHook`, and it runs at an interactive prompt where a syntax error looks like a broken terminal |
| `ollama-unit-path-is-store-only` | The Ollama unit regrowing a baked interactive `PATH`. The vendor's hand-rolled `/etc/systemd/system/ollama.service` had frozen the PATH of whatever shell ran `curl \| sh`: 65 entries, **29 of them already dead** — the whole mise install tree, `/Docker/host/bin`, and `/mnt/c/...` entries that cost a 9P round trip per lookup. `ollama serve` execs nothing but its own runners |
| `ollama-unit-exports-driver-libs` | The unit losing `LD_LIBRARY_PATH`. The bundled CUDA runners reach the host's `libcuda.so.1` only through it, and it is deliberately not in the store because the userspace driver must match the kernel one. Without it every model silently falls back to CPU — measured at 0.3 tok/s against 83.4 tok/s for `qwen2.5:7b` |
| `ollama-unit-pins-gpu-library` | The Ollama unit going back to discovering its GPU at boot. Unpinned, `ollama serve`'s first CUDA probe ran under a ~30s watchdog that the cold WSL2 GPU paravirtualisation path usually lost, so it served on the CPU at 4 of 12 starts. Requires `OLLAMA_LLM_LIBRARY` to name a library the bundle really ships, and runs the `ExecStartPre` warm-up in the sandbox: it must open that same `libggml-cuda.so`, exit 0 with no GPU, and fit inside a `TimeoutStartSec` above systemd's 90s. It greps the loader's `LD_DEBUG=files` trace files directly: piped in through `cat` under stdenv's pipefail, `grep -q` exiting on the match sent SIGPIPE to `cat` and failed the check at random (master red at 7adf497) |
| `ollama-gpu-library-has-native-sass` | The Ollama unit being pinned to a GPU library with no native code (SASS) for this GPU. Ollama 0.33.2's `cuda_v13` is PTX-only, so the driver JIT-compiled each kernel the first time the server launched it — a 76s embedder load and embeds of up to 34s on an empty JIT cache, and live a ~4s embed one prompt in five, which blew the 6s recall budget. Reads the pinned `libggml-cuda.so`'s fatbin (`checks/cuda-fatbin-archs.py`, cross-checked against `cuobjdump`) and requires SASS for `my.ollama.cudaArch` |
| `kg-recall-hook-probes-before-spending` | The knowledge-graph read hooks going back to discovering a dead embedder 123s later instead of 2s earlier. The original was `kg recall … 2>/dev/null \| jq … \|\| true` followed by "empty means nothing found": three silencers on one line. Measured against an unreachable embedder it blocked **123.5s and exited 0 with zero bytes**, indistinguishable from success and longer than the hook's whole 60s budget. Requires the session-start hook to probe the embedder (bounded both ways) before its recall; requires the prompt hook's `kg-recall-service` call to carry `--connect-timeout` and `--max-time` and its `kg prompt-hook` fallback to be wrapped in `timeout`, unpiped and unsilenced. The prompt hook has had no `/api/tags` probe since 2026-12-01 (its recall's own error names the backend); `kg-read-hooks-stay-in-budget` case H proves it still reports an unreachable embedder. Also refuses `exit 2`, which would *block* the user's prompt |
| `kg-read-hooks-stay-in-budget` | The read-side hooks going back to costing tens of seconds per prompt. Every step was bounded, but by a 2s probe plus a 45s recall (and an unbounded `kg stats` at session start), and the sum is what the user waited on: over two weeks the Windows prompt hook's p50 was **46s**, nearly every prompt blocking 45s and injecting nothing, and 10 of 34 session starts were cancelled at 45s. The guard *runs* both installed hooks and the installed `kg-recall-service` against a backend that answers liveness questions and stalls on the embed, and requires the prompt hook to give up within 9s, the session-start within 11s and the service within its 4s budget; a single timeout NOT to open the breaker but a second one or a hard failure (a missing model, answered 404 as Ollama does) to; an unreachable embedder to be reported as ONE strike and an `activating` ollama unit as none; an open breaker to cost under 1.5s without touching the backend; `resume`/`fork` to do no more than probe; and the prompt hook to take the service's answer when it gives one |
| `ollama-models-pins-embedder-resident` | The embedder going back to being loaded on demand. It runs the real `ollama-pull-models` script against a fake Ollama in the sandbox and requires an `/api/embed` with `keep_alive: -1` for every `my.ollama.residentModels` entry. In 2026-11 the embedder cold-started 196 times (p50 9.4s, max 164s); a hook killed at 45s made Ollama abort the load, so the next prompt paid it again — 30 of 69 embeds on 11-28 ended 499/400. Also requires one short (8-64 word) and one long (≥1024 word) warm-up embed per model: even with native GPU code a fresh runner paid 1.1-2.6s the first time it met a 19-token or a 724-1421-token input |
| `services-bind-loopback-only` | The Qdrant or SearXNG unit publishing a port anywhere but `127.0.0.1`/`[::1]`, or using `--network host` / `--publish-all`. Both were found on `0.0.0.0` and `[::]`; neither authenticates, and under WSL mirrored networking the distro's wildcard address is the LAN too. Reads the rendered `ExecStart`, and fails if it finds no publish at all rather than passing having checked nothing |
| `services-images-pinned` | Those units running a floating tag instead of an `@sha256:` digest. With `:latest` the running version is whatever the daemon last pulled, recorded nowhere |
| `services-on-dedicated-network` | Those units falling back to Docker's default `bridge` (or `host`/`none`), or naming a network their own `ExecStartPre` does not create. On 2026-11-23 the `docker0` interface vanished while dockerd kept using it: both services went dark from WSL and Windows alike, and no new default-bridge container could start. User-defined bridges survived (`lib/docker-network.nix`) |
| `timer-oneshots-keep-old-on-switch` | A timer-started `Type=oneshot` user service without `X-SwitchMethod=keep-old` in its generated unit file. sd-switch restarts an ACTIVE oneshot whose unit changed and waits for the whole run against a 120s timeout: on 2026-11-30 a `bench-refresh` run took 134s, `hms` failed with "timed out waiting on channel", and every activation step after `reloadSystemd` — including the `current-home` GC root — never ran. Timers are discovered from the generated files, so a new one is covered the day it appears |
| `nixos-trial-home-is-inert` | The NixOS trial profile (`gfoster@nixos`) gaining a user unit or activation step that is not on its allowlist, or an allowed step that mentions `/mnt/c`. It imports `wsl.nix` and subtracts, so a service added there for Debian would otherwise start in both distros, which share one network namespace: a port conflict at best, a second publisher of the live Bench at worst |
| `nixos-trial-system-shares-nothing` | The trial NixOS system running sshd, tailscaled, avahi, cloudflared, Docker or a model/search service beside Debian's, any socket unit listening on a port number, or the services that write shared state: `firewall`, `nftables` and `systemd-sysctl` |
| `branch-policy-hook` | The specflow branch-policy hook losing worktree-awareness, or ceasing to fail closed. It shipped blocking every worktree commit as if it were on master; the first fix then turned every parse miss into a silent ALLOW; a later review found `HEAD:master` / `+master` pushes and git behind `env`, `sudo` or `bash -c` going straight past it. Runs the shipped hook against the case matrix in `modules/claude-specflow/tests`, in both directions |
| `mcp-servers-deps-from-nix` | An MCP server whose dependencies do not come from Nix. Allowlist, not denylist: every declared server must name the derivation that supplies its deps, that derivation must be in the registered command's runtime closure, and the server is started in the build sandbox (no network, empty `~/.cache`) and must answer `initialize` and a non-empty `tools/list`. orrery-mcp's launcher used `uv run --script` and stalled 25s on a cold cache; porkbun ran unpinned `npx -y` with API secrets in its env; and a nixpkgs bump to python mcp 2.2.0 killed claude-kg and searxng on import with every build green. orrery is the one server not started (its source is not vendored), and the derivation records that |
| `claude-home-guard-wired` | The home-root write guard being defined but not referenced from `settings.json` under `PreToolUse`/`PostToolUse` with the right matchers. A hook nothing invokes refuses nothing |
| `claude-home-guard-decides` | The same guard being wired but WRONG. Two earlier versions built cleanly, were wired identically and did not work — one had its `tr` reduced to a no-op by Nix indented-string escaping. Runs the built hook against the policy matrix |
| `windows-bridge-attribution` | The managed fragment for the *Windows* `settings.json` losing the empty `attribution` block. `claude-settings-guards` cannot see that file, so it went on passing while Windows sessions added `Co-Authored-By` trailers that the same work from WSL did not |
| `windows-bridge-no-store-paths` | A `/nix/store` path reaching the Windows fragment. That file is merged and never regenerated, so the path is not refreshed: it dangles at the next rebuild and the hook silently stops running on the Windows side only. Hook binaries must be named by `windowsProfileBin`, which renders them under the active generation's `home-path/bin` |
| `windows-bridge-no-nix-profile` | A merged Windows fragment reaching a binary through `~/.nix-profile/bin`. That path is missing for the 8-46 s of every switch (`nix profile remove`, then a separate `nix profile install`), and every Windows hook fired in the window exited 127 — eight times for the home-root guard, once for `kg-prompt-recall-hook`, each inside a switch window to the second. Crossings go through `~/.local/state/home-manager/gcroots/current-home/home-path/bin`, which is repointed atomically |
| `windows-bridge-profile-bins-exist` | Any name crossed to Windows through `home-path/bin` — three kg hooks and five MCP servers, derived from the options — that no package in `home.packages` provides. The weaker, complete partner of `windows-bridge-profile-bin-installed`: any provider satisfies it, which is enough because the failure is `command not found`, reported on Windows only as "failed to connect". Not hypothetical: `porkbun-mcp` was missing from `home.packages` when the MCP servers first crossed |
| `windows-bridge-claude-kg-hooks` | The three claude-kg hooks ceasing to be generated for Windows. They were hand-typed in `C:\Users\<winuser>\.claude\settings.json` and existed nowhere in this repo, so a rebuilt WSL instance ran the knowledge graph on one side only. `kg-capture-hook-win` is built solely for that caller and had no in-repo consumer at all. Since 2026-12-01 it also requires the UserPromptSubmit one to go through `claude-hook-via-service.sh` (curl.exe to `kg-recall-service`) AND to carry the `wsl.exe … kg-prompt-recall-hook` crossing it falls back to |
| `windows-bridge-hook-via-service-falls-back` | The Windows prompt hook's curl.exe-first wrapper not doing what its command line promises. *Runs* the exact command from the fragment, with the wrapper as the bridge writes it, against a stand-in service (real curl as `curl.exe`, a recorder as `wsl.exe`): `200` → its body on stdout, exit 0; `503` → body on stderr, exit 1; any other status → reported, exit 1; none of those crosses; accepted-then-silent → reported, no crossing (the hook timeout has no room for one); nothing listening → crosses with `MSYS_NO_PATHCONV=1` and the payload on stdin byte for byte. A fallback that dropped stdin would run the hook on nothing and exit 0, indistinguishable from "nothing relevant" |
| `windows-bridge-windows-choices` | The Windows-only Claude Code choices made by hand on 2026-12-01 falling back to being hand edits: `enabledPlugins` `cloudflare@cloudflare` and `cowork-plugin-management@synced` false, the 24 `cloudflare-api` MCP skills `"off"` in `skillOverrides` under both the `cloudflare-api:` and `plugin_cloudflare_cloudflare-api:` prefixes, `.claude.json` `mcpServers.cloudflare-api` (http, `https://mcp.cloudflare.com/mcp`, no headers) and `autoUpdates: true` — and none of them reaching the WSL `settings.json` |
| `windows-bridge-profile-bin-installed` | A crossed hook naming `home-path/bin/<x>` while nothing puts `<x>` in `home.packages`. `windows-bridge-no-store-paths` forces the by-name spelling because a store path in a merged file dangles; that trade only holds if the name is really there. It is the `statusline-command.sh` failure reversed, and the WSL side keeps working throughout because it invokes the same program by store path |
| `windows-bridge-home-guard-crosses` | The home-root write rule ceasing to be enforced on the Windows side. `claude-home-guard-decides` proves the hook decides correctly on backslash and drive-letter paths; only this proves the Windows caller ever reaches it. A missing decision is invisible from WSL — `hms` keeps installing the WSL hook and the only symptom is scratch piling up in `C:\Users\<winuser>`, a directory nobody lists, which is exactly how 371 of them piled up in `/home/gfoster` |
| `windows-bridge-claude-surfaces` | A managed Claude surface — `CLAUDE.md`, the statusline, the skill bundle, the subagents — ceasing to cross to Windows. The Windows copies were made by hand in August and drifted; one skill still told agents to edit a `doom.d` that no longer exists. Dropping a bridge entry breaks nothing visibly, it just returns the file to being maintained by hand |

Plus `tmux-helper-build` and `tmux-helper-vet`, which are ordinary builds rather
than guards.

See [.github/SETUP.md](.github/SETUP.md) for detailed CI setup instructions.

## Module options

Every module gates on one `my.<name>.enable`. Three places switch them on, and
which one matters: `home/common.nix` (shared, overridable per host), a
`home/hosts/*.nix` layer (machine-specific), or the inline module in
`flake.nix` (every config, not host-overridable). This is the whole set — if a
module is not listed here, it does not exist:

| Option | Module | Where it is enabled |
|---|---|---|
| `my.zsh.enable` | `zsh.nix` | common |
| `my.git.enable`, `my.git.signing.enable` | `git.nix` | common |
| `my.gpg.enable` | `gpg.nix` | common (+ darwin overrides) |
| `my.btop.enable` | `btop.nix` | common |
| `my.devTools.enable` | `dev-tools.nix` | common — **not a safe thing to turn off**, see the table at the top |
| `my.sops.enable` | `sops.nix` | common |
| `my.dockerTerminal.enable` | `docker-terminal.nix` | common |
| `my.emacs.enable` | `emacs/default.nix` | `flake.nix` — every config, with `package` set to the vanilla build |
| `my.emacsDoctor.enable` | `emacs-doctor/default.nix` | `flake.nix` — every config (module itself is Linux-gated) |
| `my.emacsMcp.enable`, `my.emacsMcp.allowEval` | `emacs-mcp.nix` | common; `allowEval` is set nowhere, so it stays off. It sets `EMACS_MCP_ALLOW_EVAL=1`. Without that, `emacs_eval` is not listed and a call to it is refused |
| `my.claudeCode.enable` | `claude-code.nix` | common |
| `my.claudeSkills.enable` | `claude-skills.nix` | common |
| `my.claudeSpecflow.enable` | `claude-specflow.nix` | common |
| `my.claudeKg.enable` | `claude-kg/default.nix` | WSL host |
| `my.searxng.enable` | `searxng/default.nix` | WSL host |
| `my.orreryMcp.enable` | `orrery-mcp/default.nix` | WSL host |
| `my.ollama.enable` | `ollama/default.nix` | WSL host — the only machine with a GPU; `driverLibraryPath` defaults to WSL's `/usr/lib/wsl/lib` |
| `my.benchRefresh.enable` | `bench-refresh.nix` | WSL host — `bench.json` is a scan of that box; requires `my.emacs.enable` |
| `my.scottappAgents.enable` | `claude-scottapp-agents.nix` | WSL host — renders from the checkout there and crosses through the bridge |
| `my.windowsBridge.enable` | `windows-bridge.nix` | WSL host — files are contributed by `gpg.nix` and `claude-code.nix` |
| `my.tmux.enable` | `tmux/default.nix` | `flake.nix` — every config (also sets `theme.preset = "nord"`) |
| `my.tmuxHelper.enable` | `tmux-helper/default.nix` | `flake.nix` — every config |
| `my.displayplacer.enable` | `displayplacer.nix` | darwin |
| `my.zscalerBypass.enable` | `zscaler-bypass.nix` | corporate Mac |

One option set has no `enable`: `my.homebrew.{casks,formulas}` is declared by
`home/darwin.nix` (not a module) and filled per Mac in `home/hosts/*.nix`.

## Flake apps

Things you can `nix run` from this flake. All but the default run without
switching your profile:

| App | What it does |
|---|---|
| `nix run '.'` | The default app, `activate-home`: **does switch** — runs `home-manager switch --flake ~/.config/home-manager#$USER@<system> -b backup` for whoever invokes it (resolved at runtime, so multi-user Macs get the right config). Note it builds `~/.config/home-manager`, not the directory you ran it from |
| `nix run '.#docker-test'` | Build the terminal Docker image and test it locally (Linux only) |
| `nix run '.#install-hooks'` | Install the git pre-commit hooks, and materialise the pinned linters at `.direnv/lint-tools` (GC-rooted) so the dev-shell can put them on `PATH` without evaluating them on every `cd`. `--uninstall` removes them |
| `nix run '.#emacs-vanilla'` | Throwaway **foreground** Emacs — no daemon, no socket, no `hms`, so it cannot collide with the running daemon. Its `--init-directory` is a read-only store path on purpose: that run *is* the test that `early-init.el` redirects every writable path out of `user-emacs-directory`. |
| `nix run '.#tmux-experimental'` | tmux on the parallel `experimental` socket (`tmux -L experimental`) — the parallel-instance pattern this repo used to trial the config before it took the default slot. It has since graduated: `conf-experimental.nix` *is* the daily driver now, so this app is the same config on a second socket |
| `nix run '.#tmux-helper-install'` | Install `/usr/local/bin/tmux-helper` (macOS/BeyondTrust stable path) |

Buildable packages, not apps: `.#lint-tools` is the symlinkJoin of every
linter this repo gates on — `alejandra`, `statix`, `deadnix`, `shellcheck`,
`actionlint` — out of *this* flake's nixpkgs. `verify.sh` and the CI lint job
both resolve that derivation rather than `nix run nixpkgs#<tool>`, so local and
CI agree by construction instead of by coincidence; `lint-tools-pinned` guards
it. `.#home-<username>` is any declared user's activation package. Also
buildable: `.#tmux-helper` (the Go binary), `.#dockerImage` /
`.#dockerImageStream` / `.#dockerImageSlim` (the terminal images — the stream
variants pipe into `docker load` without materialising a tarball), and
`.#default`, which is the activation package for this host.

`packages.emacs-vanilla` and `packages.emacs-doctor` are exposed on Linux only,
so `nix flake check` does not try to build them on darwin.

## Docker

```bash
# Build and test locally
nix run '.#docker-test'

# Pull from Docker Hub (replace <dockerhub-user> from config.nix)
docker run -it --rm <dockerhub-user>/terminal:latest
```

## Caches

Uses [Cachix](https://cachix.org) for binary caching. Bootstrap configures this automatically based on `config.nix`.

For forks, either:
1. Create your own Cachix cache and update `repo.cachixCache` in `config.nix`
2. Remove the cachix lines from `~/.config/nix/nix.conf` to skip

## Adding a New Module

1. Create `modules/mymodule.nix`:
```nix
{ config, lib, pkgs, ... }:
let cfg = config.my.mymodule;
in {
  options.my.mymodule = {
    enable = lib.mkEnableOption "my module";
  };
  config = lib.mkIf cfg.enable {
    # configuration here
  };
}
```

2. Import in `flake.nix` modules list
3. Enable in `home/common.nix`: `my.mymodule.enable = true;`

## License

MIT
