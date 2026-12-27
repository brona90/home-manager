# What the NixOS-WSL distro takes over from Debian, and only then.
#
# Imported always, enabled nowhere: `my.cutover.enable' stays false for as long
# as Debian runs beside this distro. All WSL2 distros share one network
# namespace, so a second sshd, tailscaled or avahi-daemon is not a separate
# host -- it competes for the ports, for the tailscale0 interface and for the
# mDNS name Debian is using.
#
# The same sharing is why "off" does more than leave services out.
# systemd-sysctl.service writes NixOS's kernel defaults at boot, and Debian
# runs on that kernel: compared with the live values on 2026-12-27 it would
# have halved fs.inotify.max_user_watches and changed kernel.kptr_restrict and
# the IPv6 use_tempaddr default. (The other such default, the firewall, is
# already masked by NixOS-WSL -- also after cutover, so nothing in this distro
# filters what reaches sshd. That is Windows' firewall's job.)
#
# cloudflared is deliberately not here. Its NixOS module keys tunnels by ID,
# and this repository is public: tunnel IDs and hostnames do not go in it. At
# cutover, run it from a token file decrypted by sops-nix.
{
  config,
  lib,
  ...
}: let
  cfg = config.my.cutover;
  user = config.wsl.defaultUser;
in {
  options.my.cutover.enable =
    lib.mkEnableOption "the network services this distro takes over once Debian is retired";

  config = lib.mkMerge [
    (lib.mkIf (!cfg.enable) {
      systemd.services.systemd-sysctl.enable = false;
    })

    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = config.users.users.${user}.openssh.authorizedKeys.keys != [];
          message = "my.cutover.enable: sshd is key-only, so set users.users.${user}.openssh.authorizedKeys.keys first.";
        }
      ];

      services = {
        openssh = {
          enable = true;
          # Not 22: Windows' own OpenSSH server may hold that one.
          ports = [2222];
          settings = {
            PasswordAuthentication = false;
            KbdInteractiveAuthentication = false;
            PermitRootLogin = "no";
          };
        };

        tailscale.enable = true;

        avahi = {
          enable = true;
          nssmdns4 = true;
          publish = {
            enable = true;
            addresses = true;
          };
        };
      };
    })
  ];
}
