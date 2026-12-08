# ThinkPad hardware: initrd modules, firmware, the trackpoint, wifi across
# hibernation, and fwupd.
{
  config,
  lib,
  pkgs,
  ...
}:

{
  boot = {
    initrd.availableKernelModules = [
      "nvme"
      "xhci_pci"
      "usb_storage"
      "sd_mod"
    ];
    kernelModules = [ "kvm-amd" ];
  };

  hardware = {
    cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
    enableAllFirmware = true;
    trackpoint = {
      enable = true;
      sensitivity = 45;
    };
  };

  # The wifi card (Qualcomm QCNFA765, ath11k_pci) doesn't survive hibernation:
  # on restore the driver tries to wake the chip from its suspended (M3) state,
  # but S4 powered it off, so MHI never comes back ("failed to resume mhi: -5")
  # and wifi stays dead until a cold boot. Suspend is fine. Unload the driver
  # for hibernation and load it again on resume, so the card initialises from
  # scratch like it does at boot.
  systemd.services.ath11k-hibernate = {
    description = "Unload ath11k_pci across hibernation";
    wantedBy = [
      "hibernate.target"
      "hybrid-sleep.target"
      "suspend-then-hibernate.target"
    ];
    before = [ "sleep.target" ];
    # stopped (and so ExecStop reloads the driver) once the sleep target goes away on resume
    unitConfig.StopWhenUnneeded = true;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.kmod}/bin/modprobe -r ath11k_pci";
      ExecStop = "${pkgs.kmod}/bin/modprobe ath11k_pci";
    };
  };

  # BIOS, embedded controller and device firmware from LVFS:
  # `fwupdmgr refresh && fwupdmgr get-updates`, then `fwupdmgr update`.
  services.fwupd.enable = true;
}
