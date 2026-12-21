# Desktop: AMD CPU, nvidia GPU.
{ config, inputs, ... }:
{
  imports = with inputs.nixos-hardware.nixosModules; [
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

  hardware.nvidia = {
    open = false;
    modesetting.enable = true;
    powerManagement.enable = true;
    package = config.boot.kernelPackages.nvidiaPackages.stable;
  };
  boot.kernelModules = [ "nvidia_drm" ];

  # Wayland (Hyprland) on the nvidia driver
  environment.sessionVariables = {
    LIBVA_DRIVER_NAME = "nvidia";
    GBM_BACKEND = "nvidia-drm";
    __GLX_VENDOR_LIBRARY_NAME = "nvidia";
  };

  services.openssh.enable = true; # from where: system/configuration.nix

  # MEP demo server (mep-api, binds 192.168.1.219:8088): reachable from the
  # home LAN over IPv4 only. IPv6 stays closed; the server doesn't bind it.
  networking.firewall.extraCommands = ''
    iptables -A nixos-fw -i enp5s0 -s 192.168.1.0/24 -p tcp --dport 8088 -j nixos-fw-accept
  '';
  networking.firewall.extraStopCommands = ''
    iptables -D nixos-fw -i enp5s0 -s 192.168.1.0/24 -p tcp --dport 8088 -j nixos-fw-accept || true
  '';
}
