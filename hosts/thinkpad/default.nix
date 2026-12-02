# Lenovo ThinkPad T14 AMD Gen 3 (laptop).
{ inputs, pkgs, ... }:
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

  # Newer kernels (7.2 as of 2026-11) have an amdgpu regression that leaves
  # this laptop's screen black; see also the firmware pin in hardware.nix.
  boot.kernelPackages = pkgs.linuxPackages_6_12;

  # Compressed swap in RAM, used before the disk swap (priority 5 over -2).
  # Hibernation skips zram and still writes to the encrypted disk swap.
  zramSwap.enable = true;

  # ssh in over Tailscale only (`ssh tc.thinkpad`): a laptop joins untrusted
  # networks, so port 22 stays closed everywhere but the tailnet, and only
  # keys are accepted.
  services.openssh = {
    enable = true;
    openFirewall = false;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 22 ];
}
