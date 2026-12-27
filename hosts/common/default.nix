# Common NixOS settings shared across all hosts
{
  lib,
  pkgs,
  userConfig,
  gitConfig,
  ...
}: let
  # Get the first user configured for x86_64-linux
  linuxUsers =
    builtins.filter
    (user: builtins.elem "x86_64-linux" user.systems)
    userConfig.users;
  primaryUser =
    if linuxUsers == []
    then builtins.throw "No x86_64-linux user found in config.nix — add one to the users list"
    else builtins.head linuxUsers;
  inherit (primaryUser) username;
  inherit (userConfig.repo) cachixCache;
  # cachixPublicKey is optional — if omitted, run `cachix use <cache>` manually
  cachixPublicKey = userConfig.repo.cachixPublicKey or "";
in {
  nix = {
    settings = {
      experimental-features = ["nix-command" "flakes"];
      trusted-users = ["root" username];
      max-jobs = "auto";
      cores = 0;

      substituters =
        [
          "https://cache.nixos.org"
          "https://nix-community.cachix.org"
          "https://emacs.cachix.org"
        ]
        ++ lib.optional (cachixCache != "") "https://${cachixCache}.cachix.org";
      trusted-public-keys =
        [
          "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
          "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
          "emacs.cachix.org-1:b1SMJNLY/mZF6GxQE+eDBeps7WnkT0Po55TAyzwOxTY="
        ]
        ++ lib.optional (cachixPublicKey != "") cachixPublicKey;

      connect-timeout = 5;
      # No keep-outputs: with it, garbage collection keeps every build
      # dependency of everything still alive, and nix.gc below frees little.
    };

    # Root's daily collection covers the system profile, and every profile under
    # /nix/var/nix/profiles. Standalone home-manager generations live in the
    # user's own state directory: `ncgd' (modules/zsh.nix) is what expires those.
    gc = {
      automatic = true;
      options = "--delete-older-than 14d";
    };
    optimise.automatic = true;
  };

  nixpkgs.config.allowUnfree = true;

  time.timeZone = "America/New_York";

  # User configuration
  users.users.${username} = {
    isNormalUser = true;
    # Explicit because /mnt/c is mounted uid=1000 (NixOS-WSL's automount
    # options), so any other number loses write access to the Windows drives.
    uid = 1000;
    # Keep the user manager, and the units home-manager installs into it, up
    # without an open login session.
    linger = true;
    home = "/home/${username}";
    description = gitConfig.userName;
    extraGroups = ["wheel"];
    shell = pkgs.zsh;
  };

  # System packages
  programs.zsh.enable = true;

  # Passwordless sudo for wheel
  security.sudo.wheelNeedsPassword = false;
}
