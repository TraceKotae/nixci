# Poweroff-only SSH identity for the reaper Pi — copy of the CANONICAL manamesh
# module (manamesh:modules/reaper-target.nix, ADR-0026); nixci is a standalone
# flake, so it carries its own copy. If the reaper's key ever rotates, update BOTH.
#
# The break-glass kill switch (manamesh:control/rpi3-reaper/) authenticates as
# `reaper`; the forced command makes ANY successful auth exactly `systemctl
# poweroff` — no shell, no pty, no forwarding, nothing else. The matching sudo
# rule is scoped to that single command.
#
# NEVER test-authenticate with the reaper key against this host — any auth IS the
# poweroff. Verify statically (`cat /etc/ssh/authorized_keys.d/reaper`) or via a drill.
{ config, lib, pkgs, ... }:
let
  cfg = config.manamesh.reaperTarget;
  poweroff = "/run/current-system/sw/bin/systemctl poweroff";
in
{
  options.manamesh.reaperTarget = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Accept the reaper's poweroff-only SSH identity on this host.";
    };
    publicKey = lib.mkOption {
      type = lib.types.str;
      default = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILSKPzwjFWblha1Lh5KfVs5v9B7ALHSRISRkoTZKYrLN reaper@rpi3";
      description = "The reaper Pi's SSH public key (the private half exists only on the Pi's SD card).";
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.reaper = {
      isNormalUser = true;
      description = "break-glass poweroff-only identity (ADR-0026)";
      shell = pkgs.bash; # sshd runs the forced command via the login shell
      openssh.authorizedKeys.keys = [
        # `restrict` = no pty/X11/agent/port-forwarding; `command=` overrides whatever
        # the client asked to run.
        ''restrict,command="sudo ${poweroff}" ${cfg.publicKey}''
      ];
    };

    security.sudo.extraRules = [
      {
        users = [ "reaper" ];
        commands = [
          {
            command = poweroff;
            options = [ "NOPASSWD" ];
          }
        ];
      }
    ];
  };
}
