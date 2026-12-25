# Heat: the pc's case is small and hot, and on 2026-12-25 its root SSD
# stopped responding under load. Temperatures are logged to /var/log/temps
# (one CSV a day, compressed once it is over, kept 7 days), and the GPU draws less than its default 350 W.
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
in
{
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
    tmpfiles.rules = [ "e /var/log/temps - - - 7d" ];
  };
}
