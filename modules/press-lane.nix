{ estate-lib, ... }:
# modules/press-lane.nix — the press's reboot lane onto nixci (manamesh ADR-0101, [[press-one-order]]).
# msa2's update press logs in as `reboottrigger` with its reboot-lane key, and the key can only ask
# `status` — the booted system, the boot id and this box's landing state, which the self-update writes
# (modules/self-update.nix), and what nixci-press-reboot.service is doing: its state, its last run and
# the newest line it wrote — or `reboot`, which starts that unit (modules/kernel-reboot.nix) and returns
# at once; the press then waits while the unit works, names its refusal at once, and watches the boot
# (manamesh [[press-reads-reboot-unit]]). The lane is
# estate-lib's reboot-lane.nix, the one the press already drives on nas and kopia. msa2 -> nixci:22 is
# the netbird policy `srv_acc_nixci_ssh_tcp`, and msa2 pins this box's host key (manamesh
# hosts/msa2/update-press.nix).
{
  imports = [ "${estate-lib}/reboot-lane.nix" ];

  manamesh.rebootTrigger = {
    enable = true;
    # msa2's reboot-lane public key, the one nas and kopia take (manamesh hosts/kopia/configuration.nix);
    # its private half is msa2's sops secret, which the press reads.
    authorizedKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGJY7U5Vs2siJxk9xqon7EAV4BRpN/rs5jyrkrNnif0T msa2-reboot-trigger";
    stateDir = "/var/lib/nixci/state";
    rebootUnit = "nixci-press-reboot.service";
  };
}
