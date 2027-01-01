# Lenovo ThinkPad T14 AMD Gen 3 (laptop).
{ inputs, ... }:
{
  imports = [
    ./hardware.nix
    ./fan.nix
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

  services.openssh.enable = true; # from where: system/configuration.nix

  # For running jobs here from the pc: `ssh jobs@ts.thinkpad <command>`. No sudo,
  # no password and no access to the main user's home. The key is the main
  # user's, which the pc has too.
  users.users.jobs = {
    isNormalUser = true;
    description = "Jobs sent from the pc";
    openssh.authorizedKeys.keys = [ (import ../../system/ssh-pub.nix) ];
    # jobs started with `systemd-run --user` outlive the ssh connection
    linger = true;
  };
}
