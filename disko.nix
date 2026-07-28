# Disk layout for the Beelink Mini S: single 512 GB SATA SSD (generic OEM module,
# stable name via by-id). nixos-anywhere WIPES this disk at install — nixci is
# stateless by design (config in git, secrets in sops, runner state ephemeral), so
# the wipe is always acceptable and there is nothing to back up (kopia untouched).
#
# ext4 root, deliberately simpler than nixsurfer's btrfs subvolumes: no snapshots
# wanted (rollback = NixOS generations), and CI churn favors a plain allocator.
# No swap partition — zram (configuration.nix) covers the 16 GB RAM comfortably.
{
  disko.devices.disk.main = {
    type = "disk";
    device = "/dev/disk/by-id/ata-512GB_SSD_MQ08B54105824";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          size = "1G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        root = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        };
      };
    };
  };
}
