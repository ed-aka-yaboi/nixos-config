{ pkgs, ... }:
let
  # The window-management keys (../keys.fnl), which hyprland.fnl binds.
  wmKeys = import ../keys.nix { inherit pkgs; };

  # Hyprland >= 0.57 only reads Lua configs. Ours is written in Fennel and
  # compiled to Lua here, at build time, so a syntax error fails the rebuild
  # rather than the compositor. --correlate keeps Lua line numbers equal to
  # the .fnl line numbers, so Hyprland's error messages point at the source.
  # The result is then loaded once against a stand-in for Hyprland's API
  # (check.fnl), which fails the rebuild for the errors a compiler can't see.
  hyprlandConfig =
    pkgs.runCommand "hyprland-config.lua"
      {
        nativeBuildInputs = [ pkgs.luaPackages.fennel ];
      }
      ''
        fennel --compile --correlate ${./hyprland.fnl} > config.lua
        cp ${wmKeys} wm_keys.lua
        fennel ${./check.fnl} config
        cp config.lua $out
      '';
in
{

  imports = [
    ./lock.nix
    ./eww
  ];

  home.packages = with pkgs; [
    kdePackages.dolphin
    qt6.qtwayland
    libnotify
    wf-recorder # screen record
    wl-clipboard
    hyprpicker # colour picker
    hyprshot
    playerctl # media keys (see hyprland.fnl)
  ];

  programs = {
    wofi.enable = true;
  };

  services = {
    dunst = {
      enable = true;
      settings = {
        global.history_length = 50;
        # Do not disturb: off until the bar's bell enables these rules
        # (eww/scripts/dnd.sh). Critical notifications have none, so they
        # always show.
        dnd_low = {
          msg_urgency = "low";
          skip_display = true;
          enabled = false;
        };
        dnd_normal = {
          msg_urgency = "normal";
          skip_display = true;
          enabled = false;
        };
      };
    };
    # answers polkit password prompts (virt-manager, gparted, ...); user service
    # on graphical-session.target, which uwsm starts
    hyprpolkitagent.enable = true;
  };

  wayland.windowManager.hyprland = {
    enable = true;
    configType = "lua";
    # home-manager generates ~/.config/hypr/hyprland.lua, which just
    # require()s this module (shipped as ~/.config/hypr/config.lua). It
    # require()s wm_keys itself.
    extraLuaFiles = {
      config = hyprlandConfig;
      wm_keys = {
        content = wmKeys;
        autoLoad = false;
      };
    };
    systemd.enable = false;
  };

}
