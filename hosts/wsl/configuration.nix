# NixOS-WSL specific configuration.
#
# Written to be installed NEXT TO the Debian distro, not over it. What that
# rules out, and what changes when Debian is retired, is in ./cutover.nix;
# README.md, "NixOS-WSL trial", has the install steps.
{
  lib,
  pkgs,
  userConfig,
  ...
}: let
  linuxUsers =
    builtins.filter
    (user: builtins.elem "x86_64-linux" user.systems)
    userConfig.users;
  primaryUser =
    if linuxUsers == []
    then builtins.throw "No x86_64-linux user found in config.nix — add one to the users list"
    else builtins.head linuxUsers;
  inherit (primaryUser) username;
in {
  imports = [../common ./cutover.nix];

  # Also the flake attribute (nixosConfigurations.nixos), so `nrs' resolves it
  # with no suffix, and the suffix of homeConfigurations."<user>@nixos". WSL
  # names a distro after the Windows host unless told otherwise, which is what
  # Debian does; this is how a prompt says which of the two it is.
  networking.hostName = "nixos";

  wsl = {
    enable = true;
    defaultUser = username;
    docker-desktop.enable = true;
    # The Windows GPU driver's Linux half, from /usr/lib/wsl/lib.
    useWindowsDriver = true;
    # NixOS-WSL's default, stated because DNS here depends on it: Windows owns
    # the VPN and split-DNS setup, so WSL writes resolv.conf, not NixOS.
    wslConf.network.generateResolvConf = true;
  };

  # Downloaded binaries (Python wheels, npm prebuilds, vendor CLIs) expect a
  # dynamic loader and libraries at FHS paths. These add to the module's own
  # base set (zlib, zstd, libstdc++, openssl, curl, ...); they do not replace it.
  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
      gmp
      libffi
      ncurses
      glib
      libGL
    ];
  };

  # nix-ld looks only in its own library set, so an unpatched program (nvidia-smi,
  # a CUDA wheel) never finds the driver that useWindowsDriver links here.
  environment.sessionVariables.NIX_LD_LIBRARY_PATH =
    lib.mkForce "/run/current-system/sw/share/nix-ld/lib:/run/opengl-driver/lib";

  users.users.${username}.extraGroups = ["wheel" "docker"];

  # The release this host's stateful defaults come from. Never installed before
  # this, so it is not carrying anything older. Do not bump it afterwards.
  system.stateVersion = "27.05";
}
