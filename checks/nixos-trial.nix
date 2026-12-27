# Guards on what the NixOS-WSL trial distro runs while Debian runs beside it.
#
# Every WSL2 distro shares one kernel and one network namespace. A second
# Qdrant, sshd or Bench publisher is therefore not a second machine's: it takes
# the first one's port, or repeats its side effects on a live site or on
# C:\Users\<winuser>.
#
# THE HOME HALF IS AN ALLOWLIST. The trial profile imports home/hosts/wsl.nix
# and turns things off, so the likely regression is not somebody re-enabling
# Qdrant -- it is a service added to wsl.nix next month that nobody thought to
# switch off here. A list of forbidden names would pass that; this does not.
# When it fails on something harmless, add the name below with the reason.
#
# THE SYSTEM HALF IS NOT, because NixOS's own unit set moves with every
# nixpkgs bump. It refuses the named services plus any socket unit listening on
# a port number. What it cannot see is a service that opens a port itself and
# is not in the list.
#
# Both read names and unit options only, so neither builds a closure.
#
# MUTATION MATRIX, 2026-12-27. Each mutant was one option set through
# extendModules, and the resulting check built alone and its exit code read:
#
#   HOME                              RESULT (exit)
#   none (control)                    PASS (0)
#   my.claudeKg, ollama, searxng,     GUARD, naming each unit, step and
#     benchRefresh, windowsBridge,    MCP server it brings (1, all ten)
#     gpg.forwardToWindows,
#     emacs.daemon, orreryMcp,
#     scottappAgents, sops
#   a unit written as a plain file    GUARD: fluidsynth.service (1)
#     with xdg.configFile
#
#   SYSTEM
#   none (control)                    PASS (0)
#   services.openssh, tailscale,      GUARD (1, each)
#     avahi, cloudflared; sysctl on;
#     my.cutover.enable
#   a socket unit on 127.0.0.1:9999   GUARD: socket probe (1)
#   networking.firewall.enable        PASS (0), correctly: NixOS-WSL masks
#                                     firewall.service whatever that says
#   systemd.services.firewall.enable  GUARD: service firewall (1)
#     forced on
#
# Inputs, passed by checks/default.nix. Nothing in this file reads flake.nix's
# scope; if it is not in this list, it is not available here.
#   lib   -- nixpkgs.lib.
#   pkgs  -- `pkgsFor system` for the system being checked.
#   home  -- `config` of homeConfigurations."<user>@nixos".
#   nixos -- `config` of nixosConfigurations.nixos.
{
  lib,
  pkgs,
  home,
  nixos,
}: let
  allowedUserUnits = [
    # Unix sockets in this distro's own runtime directory.
    "gpg-agent.service"
    "gpg-agent.socket"
    # home-manager's own, an empty target.
    "tray.target"
  ];

  allowedActivation = [
    # home-manager's own steps.
    "checkFilesChanged"
    "checkLinkTargets"
    "createGpgHomedir"
    "installPackages"
    "linkGeneration"
    "onFilesChange"
    "reloadSystemd"
    "writeBoundary"
    # modules/claude-code.nix: merges into this distro's own ~/.claude.json.
    "claudeMcpServers"
  ];

  # stdio servers bind nothing, but claude-kg and searxng reach their backends
  # over loopback, which is Debian's loopback too: a session in the trial would
  # read and write Debian's knowledge graph.
  allowedMcpServers = ["emacs" "porkbun"];

  # From home.file, where every way of installing a user unit ends up, rather
  # than from systemd.user.services, which a unit written as a plain file skips.
  # <target>.wants/ entries are the same units again under the same base name.
  userUnits = lib.unique (map (f: baseNameOf f.target)
    (lib.filter (f: f.enable && lib.hasInfix "systemd/user/" f.target)
      (lib.attrValues home.home.file)));

  # The second net under the activation allowlist: a step allowed by name that
  # starts writing to Windows is still caught. The context is dropped because
  # only the words matter; keeping it would build everything the step names.
  windowsSteps = lib.attrNames (lib.filterAttrs
    (_: step: lib.hasInfix "/mnt/c" (builtins.unsafeDiscardStringContext step.data))
    home.home.activation);

  forbiddenServices = [
    "sshd"
    "tailscaled"
    "avahi-daemon"
    "docker"
    "ollama"
    "qdrant"
    "searx"
    # Not listeners: these write state Debian shares. See hosts/wsl/cutover.nix.
    "firewall"
    "nftables"
    "systemd-sysctl"
  ];
  runningServices = lib.attrNames (lib.filterAttrs (_: s: s.enable) nixos.systemd.services);

  # "22", "0.0.0.0:22", "[::]:22" -- as opposed to a path or an @abstract name.
  isPort = listen: builtins.match "([^/@]*:)?[0-9]+" (toString listen) != null;
  portSockets = lib.attrNames (lib.filterAttrs
    (_: s:
      s.enable
      && lib.any isPort (s.listenStreams
        ++ s.listenDatagrams
        ++ lib.toList (s.socketConfig.ListenStream or [])
        ++ lib.toList (s.socketConfig.ListenDatagram or [])))
    nixos.systemd.sockets);

  # `seen' must be non-empty, or the guard would pass having read nothing.
  guard = name: {
    seen,
    bad,
    advice,
  }:
    pkgs.runCommand name {
      seen = toString seen;
      bad = toString bad;
    } ''
      if [ -z "$seen" ]; then
        echo 'GUARD: found nothing to inspect; the configuration moved and this checked nothing.'
        exit 1
      fi
      if [ -n "$bad" ]; then
        echo "GUARD: the NixOS trial would run: $bad"
        echo '       ${advice}'
        exit 1
      fi
      echo "${name}: ok ($seen)"
      touch $out
    '';
in {
  nixos-trial-home-is-inert = guard "nixos-trial-home-is-inert" {
    seen =
      userUnits
      ++ lib.attrNames home.home.activation
      ++ lib.attrNames home.my.claudeCode.mcpServers;
    bad =
      map (n: "user unit ${n};") (lib.subtractLists allowedUserUnits userUnits)
      ++ map (n: "activation step ${n};")
      (lib.subtractLists allowedActivation (lib.attrNames home.home.activation))
      ++ map (n: "activation step ${n} (touches /mnt/c);") windowsSteps
      ++ map (n: "MCP server ${n};")
      (lib.subtractLists allowedMcpServers (lib.attrNames home.my.claudeCode.mcpServers));
    advice = "Turn it off in home/hosts/wsl-nixos-trial.nix, or allow it in checks/nixos-trial.nix.";
  };

  nixos-trial-system-shares-nothing = guard "nixos-trial-system-shares-nothing" {
    seen = runningServices;
    bad =
      map (n: "service ${n};")
      (lib.filter (n: lib.elem n forbiddenServices || lib.hasPrefix "cloudflared" n) runningServices)
      ++ map (n: "socket ${n} (listens on a port);") portSockets;
    advice = "Services Debian owns wait for my.cutover.enable (hosts/wsl/cutover.nix).";
  };
}
