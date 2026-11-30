{
  ...
}:
{
  imports = [ ./greeter.nix ];

  programs.hyprland = {
    enable = true;
    withUWSM = true;
    xwayland.enable = true;
  };

  # hyprlock comes from Home Manager, which can't write /etc/pam.d, so without
  # this it borrows su's PAM stack (and logs that on every lock).
  security.pam.services.hyprlock = { };

  environment.sessionVariables.NIXOS_OZONE_WL = "1"; # Electron/Chromium apps run as Wayland
}
