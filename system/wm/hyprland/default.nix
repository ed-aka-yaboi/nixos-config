{
  config,
  pkgs,
  lib,
  ...
}:
{
  imports = [ ./greeter.nix ];

  programs.hyprland = {
    enable = true;
    withUWSM = true;
    xwayland.enable = true;
  };

  environment.sessionVariables.NIXOS_OZONE_WL = "1"; # Electron/Chromium apps run as Wayland
}
