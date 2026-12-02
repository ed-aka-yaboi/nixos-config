# Lock screen (hyprlock) and idle handling (hypridle). Stylix colours the lock
# screen; hypridle runs as a user service on graphical-session.target.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  brightnessctl = lib.getExe pkgs.brightnessctl;
  hyprctl = "${config.wayland.windowManager.hyprland.package}/bin/hyprctl";
  # The Hyprland config is Lua, so `hyprctl dispatch` takes a Lua dispatcher;
  # the hyprlang form `dpms off` doesn't parse. "on"/"off", never a bare
  # string: anything else toggles.
  dpms = action: "${hyprctl} dispatch 'hl.dsp.dpms({action = \"${action}\"})'";
  keyboard = "tpacpi::kbd_backlight";
in
{
  programs.hyprlock = {
    enable = true;
    # just the layout; only what differs from hyprlock's defaults
    settings.input-field = {
      size = "200, 50";
      outline_thickness = 3;
      dots_size = 0.33;
      dots_spacing = 0.15;
      dots_center = false;
      fade_timeout = 0; # hide the empty field straight away
      fail_text = "<i>$FAIL <b>($ATTEMPTS)</b></i>";
      position = "0, -20";
    };
  };

  services.hypridle = {
    enable = true;
    settings = {
      general = {
        lock_cmd = "${lib.getExe' pkgs.procps "pidof"} hyprlock || ${lib.getExe config.programs.hyprlock.package}";
        before_sleep_cmd = "loginctl lock-session";
        after_sleep_cmd = dpms "on"; # so the screen doesn't need a key press to wake
      };
      listener = [
        {
          timeout = 150; # 2.5 min: keyboard backlight off
          on-timeout = "${brightnessctl} -sd ${keyboard} set 0";
          on-resume = "${brightnessctl} -rd ${keyboard}";
        }
        {
          timeout = 290; # ~5 min: dim the screen to 10%
          on-timeout = "${brightnessctl} -s set 10%";
          on-resume = "${brightnessctl} -r";
        }
        {
          timeout = 1800; # 30 min: lock
          on-timeout = "loginctl lock-session";
        }
        {
          timeout = 1900; # then turn the screen off
          on-timeout = dpms "off";
          on-resume = dpms "on";
        }
      ]
      # 1 h: suspend, on laptops only. A desktop that is on stays on, as a
      # server: Tailscale ssh, its Nix cache, remote builds.
      ++ lib.optional config.my.hasBattery {
        timeout = 3600;
        on-timeout = "systemctl suspend";
      };
    };
  };
}
