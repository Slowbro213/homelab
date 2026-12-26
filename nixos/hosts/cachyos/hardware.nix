{ lib, modulesPath, ... }:
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];
  # Baseline — nixos-anywhere regenerates/refines this at install (--generate-hardware-config).
  boot.initrd.availableKernelModules = [ "nvme" "xhci_pci" "usbhid" "usb_storage" "sd_mod" ];
  boot.loader.systemd-boot.enable = true;
  # A crash on 2026-11-25 looked like bad memory. Start it once with `bootctl set-oneshot memtest86.conf`.
  boot.loader.systemd-boot.memtest86.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;
  hardware.cpu.amd.updateMicrocode = lib.mkDefault true;
  nixpkgs.hostPlatform = "x86_64-linux";
}
