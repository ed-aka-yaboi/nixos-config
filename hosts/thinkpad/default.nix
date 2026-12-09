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

  # Compressed swap in RAM, used before the disk swap (priority 5 over -2).
  # Hibernation skips zram and still writes to the encrypted disk swap.
  zramSwap.enable = true;

  # ssh in over Tailscale only (`ssh ts.thinkpad`): a laptop joins untrusted
  # networks, so port 22 stays closed everywhere but the tailnet.
  services.openssh = {
    enable = true;
    openFirewall = false;
  };
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 22 ];

  # Smart-card daemon: the YubiKey's PIV (CCID) interface needs it. The MEP
  # RAG master key is a software secret wrapped to PIV keys, so it can be
  # backed up to more YubiKeys later.
  services.pcscd.enable = true;
}
