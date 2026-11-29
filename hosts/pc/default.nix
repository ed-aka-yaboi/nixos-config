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

  services.openssh.enable = true;
}
