# Host: the NixOS-WSL distro while it runs NEXT TO the Debian one (TRIAL).
# Selected by users.*.namedHosts.nixos in config.nix and exposed as
# homeConfigurations."gfoster@nixos".
#
# It is home/hosts/wsl.nix with one kind of thing removed: whatever Debian is
# already doing. Every WSL2 distro shares one kernel and one network namespace,
# so a second copy of a service does not run beside the first -- it fights it
# for the port, or, where nothing binds, it quietly does the same job twice
# (two Bench publishers, two writers of C:\Users\<winuser>).
#
# An import plus mkForce rather than a copied file, so a setting added to
# wsl.nix reaches this profile too. The risk in that direction is a NEW service
# arriving here uninvited; checks/nixos-trial.nix is an allowlist for exactly
# that reason.
#
# CUTOVER: when Debian is retired, point config.nix's x86_64-linux mapping and
# this one at the same host file and delete this one. README.md, "NixOS-WSL
# trial", has the order.
{lib, ...}: {
  imports = [./wsl.nix];

  my = {
    # Bind ports Debian's copies hold (6333/6334, 7717, 11434, 8888). claudeKg
    # also brings kg-snapshot (a timer) and the kg MCP server and hooks, which
    # over the shared loopback would read and WRITE Debian's graph.
    claudeKg.enable = lib.mkForce false;
    ollama.enable = lib.mkForce false;
    searxng.enable = lib.mkForce false;

    # Publishes to a live site from an hourly Persistent timer, and describes
    # the machine it ran on -- the wrong one, from here.
    benchRefresh.enable = lib.mkForce false;

    # Writes into C:\Users\<winuser>, which has one owner: Debian.
    windowsBridge.enable = lib.mkForce false;

    # Off means the local gpg-agent, on unix sockets private to this distro,
    # instead of a second bridge contending for the YubiKey. No signing key is
    # reachable that way, so a signed commit fails here; see README.md.
    gpg.forwardToWindows = lib.mkForce false;

    # `em' still works: it starts a daemon on demand on this distro's own
    # socket. What is off is the one started with the session.
    emacs.daemon.enable = lib.mkForce false;

    # Both work on checkouts that live in Debian's home directory.
    orreryMcp.enable = lib.mkForce false;
    scottappAgents.enable = lib.mkForce false;

    # NOT a collision. This distro gets its own age key, and until that key is
    # a recipient of secrets/secrets.yaml, sops-nix.service cannot decrypt and
    # its activation step (`systemctl restart --user sops-nix') fails the
    # switch. Delete this line, and add the two sops names to the allowlist in
    # checks/nixos-trial.nix, once the key is in .sops.yaml.
    sops.enable = lib.mkForce false;
  };
}
