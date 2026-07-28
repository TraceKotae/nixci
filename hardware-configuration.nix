# Hand-authored from a live audit of the 26.05 installer on the box (2026-07-28):
# Beelink Mini S (AZW "MINI S") · Intel N100 (Alder Lake-N, 4c) · 16 GB RAM ·
# 512 GB SATA SSD (Alder Lake-N AHCI) · Realtek RTL8111 GbE (in-kernel r8169) ·
# Intel CNVi Wi-Fi (present, deliberately unused — LAN-only box) · UEFI.
# Filesystems are owned by disko.nix — do not regenerate this file with
# nixos-generate-config.
{ lib, ... }:
{
  # SATA boot disk + USB (installer/recovery keyboards and sticks).
  boot.initrd.availableKernelModules = [ "ahci" "xhci_pci" "usb_storage" "usbhid" "sd_mod" ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ "kvm-intel" ];
  boot.extraModulePackages = [ ];

  hardware.cpu.intel.updateMicrocode = true;
  hardware.enableRedistributableFirmware = true;

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
