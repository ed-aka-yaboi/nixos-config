# Heat: the pc's case is small and hot, and on 2026-12-25 its root SSD
# stopped responding under load. Temperatures are logged to /var/log/temps
# (one CSV a day, compressed once it is over, kept 7 days), the GPU draws less
# than its default 350 W, and the fans follow the SSDs and the GPU as well as
# the processor.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  gpuWatts = 250;
  nvidia = config.hardware.nvidia.package.bin;

  temp-log = pkgs.writeShellApplication {
    name = "temp-log";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.zstd
      nvidia
    ];
    text = builtins.readFile ./temp-log.sh;
  };

  fan-control = pkgs.writeShellApplication {
    name = "fan-control";
    runtimeInputs = [ nvidia ];
    text = builtins.readFile ./fan-control.sh;
  };
in
{
  # the board's fan controller, an IT8688E, which the kernel's own it87 driver
  # doesn't know
  boot = {
    extraModulePackages = [ config.boot.kernelPackages.it87 ];
    kernelModules = [ "it87" ];
  };

  systemd = {
    services = {
      temp-log = {
        description = "Log temperatures and load to /var/log/temps";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = lib.getExe temp-log;
          LogsDirectory = "temps";
          Restart = "always";
          RestartSec = "10s";
        };
      };

      fan-control = {
        description = "Set the fans from the CPU, GPU and SSD temperatures";
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-modules-load.service" ];
        # never give up restarting
        startLimitIntervalSec = 0;
        serviceConfig = {
          ExecStart = lib.getExe fan-control;
          # back to the BIOS's curves, even if it was killed
          ExecStopPost = "${lib.getExe fan-control} --release";
          Restart = "always";
          RestartSec = "2s";
          TimeoutStopSec = "5s";
        };
      };

      gpu-power-limit = {
        description = "Limit the GPU to ${toString gpuWatts} W";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          # persistence mode first: without it the driver forgets the limit
          # whenever nothing has the GPU open
          ExecStart = [
            "${lib.getExe' nvidia "nvidia-smi"} --persistence-mode=1"
            "${lib.getExe' nvidia "nvidia-smi"} --power-limit=${toString gpuWatts}"
          ];
        };
      };
    };
    tmpfiles.rules = [
      "e /var/log/temps - - - 7d"
      # fan-control's state, and what the user may ask of it
      "d /run/fan-control 0755 root root -"
      "d /run/fan-control/request 0755 ${config.my.user} users -"
    ];
  };
}
