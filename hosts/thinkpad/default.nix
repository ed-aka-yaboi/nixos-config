# Lenovo ThinkPad T14 AMD Gen 3 (laptop).
{ inputs, ... }:
{
  imports = [
    ./hardware.nix
    inputs.nixos-hardware.nixosModules.lenovo-thinkpad-t14-amd-gen3
  ];

  my = {
    user = "sigkill";
    email = "37976322+ed-aka-yaboi@users.noreply.github.com";
    hasBattery = true;
    disk = "nvme0n1";
  };

  nixpkgs.hostPlatform = "x86_64-linux";
}
