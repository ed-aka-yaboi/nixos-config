# Desktop: AMD CPU, nvidia GPU.
{ inputs, ... }:
{
  imports = with inputs.nixos-hardware.nixosModules; [
    ./thermals.nix
    common-gpu-nvidia-nonprime # a desktop: no iGPU to offload from
    common-cpu-amd
    common-pc
    common-pc-ssd
  ];

  my = {
    user = "sigkill";
    email = "37976322+ed-aka-yaboi@users.noreply.github.com";
    disk = "nvme1n1";
  };

  nixpkgs.hostPlatform = "x86_64-linux";

  # Firmware files for the devices, such as the wifi card (Intel AX200), which
  # does nothing without its own. Also turns on AMD microcode updates.
  hardware.enableRedistributableFirmware = true;

  # Compressed swap in RAM, used before the disk swap (priority 5 over -2): the
  # disk swap is on the root SSD, which heavy swapping overheats.
  zramSwap.enable = true;

  hardware.nvidia = {
    open = false;
    powerManagement.enable = true;
  };
  boot.kernelModules = [ "nvidia_drm" ];

  # Wayland (Hyprland) on the nvidia driver
  environment.sessionVariables = {
    LIBVA_DRIVER_NAME = "nvidia";
    GBM_BACKEND = "nvidia-drm";
    __GLX_VENDOR_LIBRARY_NAME = "nvidia";
  };

  services.openssh.enable = true; # from where: system/configuration.nix

  # Ports 8088-8099 are for demos on the home LAN: a server that takes a free
  # one, on 0.0.0.0 or this machine's LAN address, needs no change here. The
  # whole LAN can reach it, so anything private needs its own login. IPv4 only;
  # IPv6 stays closed. In use: 8088 mep-api, 8090 the Vynnset dashboard.
  networking.firewall.extraCommands = ''
    iptables -A nixos-fw -i enp5s0 -s 192.168.1.0/24 -p tcp --dport 8088:8099 -j nixos-fw-accept
  '';
}
