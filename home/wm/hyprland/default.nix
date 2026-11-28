{ config, pkgs, ... }:
let
  powermenu = pkgs.writeShellScriptBin "powermenu" ''
    # Launching wofi with options "shutdown" and "lock"
    chosen_option=$(echo -e "shutdown\nlock" | ${pkgs.wofi}/bin/wofi --dmenu)

    # Switch case statement to handle chosen options
    case $chosen_option in
        "shutdown")
            shutdown now
            ;;
        "lock")
            ${pkgs.hyprlock}/bin/hyprlock
            ;;
        *)
            echo "Invalid option"
            ;;
    esac

  '';

  # Hyprland >= 0.57 only reads Lua configs. Ours is written in Fennel and
  # compiled to Lua here, at build time, so a syntax error fails the rebuild
  # rather than the compositor. --correlate keeps Lua line numbers equal to
  # the .fnl line numbers, so Hyprland's error messages point at the source.
  hyprlandConfig = pkgs.runCommand "hyprland-config.lua"
    { nativeBuildInputs = [ pkgs.luaPackages.fennel ]; }
    "fennel --compile --correlate ${./hyprland.fnl} > $out";
in
{

  imports = [
    ./lock.nix
    ./eww
  ];

  home.packages = with pkgs;
    [
      kdePackages.dolphin
      qt6.qtwayland
      libnotify
      wf-recorder # screen record
      wl-clipboard
      hyprcursor
      hyprpicker # colour picker
      hyprshot
      playerctl # media keys (see hyprland.fnl)
      powermenu
    ];

  programs = {
    wofi.enable = true;
  };

  services = {
    dunst.enable = true;
    # answers polkit password prompts (virt-manager, gparted, ...); user service
    # on graphical-session.target, which uwsm starts
    hyprpolkitagent.enable = true;
  };

  wayland.windowManager.hyprland = {
    enable = true;
    configType = "lua";
    # home-manager generates ~/.config/hypr/hyprland.lua, which just
    # require()s this module (shipped as ~/.config/hypr/config.lua).
    extraLuaFiles.config = hyprlandConfig;
    systemd.enable = false;
  };

}
