# Lets the bar run the fan at full speed. The firmware controls it otherwise.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  fan-control = pkgs.writeShellApplication {
    name = "fan-control";
    runtimeInputs = [ pkgs.coreutils ];
    runtimeEnv.REQUEST_USER = config.my.user;
    text = builtins.readFile ./fan-control.sh;
  };
in
{
  # the driver refuses to set the fan without this; read when it loads, so a
  # change needs a restart
  boot.extraModprobeConfig = "options thinkpad_acpi fan_control=1";

  systemd.services.fan-control = {
    description = "Run the fan at full speed on request";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" ];
    # never give up restarting
    startLimitIntervalSec = 0;
    serviceConfig = {
      ExecStart = lib.getExe fan-control;
      # back to the firmware's curve, even if it was killed
      ExecStopPost = "${lib.getExe fan-control} --release";
      # it exits cleanly when the driver won't let it set the fan
      Restart = "on-failure";
      RestartSec = "2s";
      TimeoutStopSec = "5s";
    };
  };
}
