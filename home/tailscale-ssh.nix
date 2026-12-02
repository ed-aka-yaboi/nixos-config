# `ssh ts.<machine>` reaches any machine in the tailnet over Tailscale, by its
# Tailscale name, wherever you are: `ssh ts.pc`, `ssh ts.thinkpad`. Plain
# `ssh pc` still means the LAN. `tailscale nc` asks tailscaled for the route,
# so this needs neither MagicDNS nor the tailnet's domain written here.
#
# `update-<host>` (one per host in flake.nix) updates that machine from
# anywhere: over Tailscale it pulls the latest config and runs `nh os switch`.
{ pkgs, hosts, ... }:
let
  update =
    host:
    pkgs.writeShellApplication {
      name = "update-${host}";
      runtimeInputs = [ pkgs.openssh ];
      # -t gives the far side a terminal, so sudo (run by nh) can ask for your
      # password and git's and nh's output streams back here as it runs.
      text = ''
        exec ssh -t -o ConnectTimeout=15 ts.${host} \
          'cd ~/nixos-config && git pull --ff-only && nh os switch'
      '';
    };
in
{
  programs.ssh = {
    enable = true;
    enableDefaultConfig = false; # only the rule below; OpenSSH's own defaults
    matchBlocks."ts.*".proxyCommand =
      "sh -c 'exec ${pkgs.tailscale}/bin/tailscale nc \"\${1#ts.}\" \"$2\"' sh %n %p";
  };

  home.packages = map update hosts;
}
