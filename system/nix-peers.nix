# The hosts share their Nix stores over Tailscale, and a host can hand its
# builds to another one while that one is idle.
#
# Binary cache: every host serves its store with harmonia on the tailnet.
# Each host reaches the others' through a local port (127.0.0.1:<port>) that
# forwards over `tailscale nc`, so no Tailscale address or domain is written
# here. Paths are not signed; `trusted` accepts them because only the named
# peer can answer through Tailscale. An offline peer fails fast (ts-nc pings
# first) and, with `fallback`, Lix just skips that cache for a minute.
#
# Remote builds: a host listed in flake.nix's `remoteBuilders` checks its
# builders every 15s (nix-peer-builders). A builder is used only while it
# answers over a direct (not relayed) path and less than `busyPercent` of its
# CPU goes to things other than Nix, i.e. nobody is gaming or compiling on
# it. Builds run in its nix-daemon (ssh-ng forwards there), so the builds we
# send it don't count as busy. Lix rereads the machines file for every
# derivation, so this takes effect without restarting anything. Builds
# already running there finish there; the builder runs them at batch/idle
# priority so they yield to whoever is using it.
{
  config,
  lib,
  pkgs,
  hosts,
  remoteBuilders,
  ...
}:
let
  inherit (config.networking) hostName;
  peers = lib.remove hostName hosts;
  builders = remoteBuilders.${hostName} or [ ];
  isBuilder = lib.any (lib.elem hostName) (lib.attrValues remoteBuilders);
  hostKeys = import ./host-keys.nix;

  cachePort = 5000; # harmonia, on tailscale0
  loadPort = 5001; # nix-peer-load, on tailscale0
  # 127.0.0.1 port that forwards to a peer's cache, fixed per host
  forwardPort = peer: 5100 + lib.lists.findFirstIndex (h: h == peer) null hosts;

  busyPercent = 10; # of all CPUs, in use outside Nix

  # ts-nc HOST PORT: a byte stream to HOST:PORT over Tailscale, for ssh's
  # ProxyCommand and the cache forwarders. HOST may carry the "ts." prefix.
  # Fails at once when HOST does not answer, instead of hanging on a peer
  # that is asleep.
  ts-nc = pkgs.writeShellApplication {
    name = "ts-nc";
    runtimeInputs = [ pkgs.tailscale ];
    text = ''
      host=''${1#ts.}
      port=$2
      if ! tailscale ping --c 1 --timeout 2s "$host" >/dev/null 2>&1; then
        echo "ts-nc: $host is not answering over Tailscale" >&2
        exit 1
      fi
      exec tailscale nc "$host" "$port"
    '';
  };

  # Prints the share (0-100) of this machine's CPU time, over 2 seconds,
  # spent outside nix-daemon: what a person here is doing.
  nix-peer-load = pkgs.writeShellApplication {
    name = "nix-peer-load";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.getconf
    ];
    text = ''
      cg=/sys/fs/cgroup/system.slice/nix-daemon.service/cpu.stat
      usec_per_tick=$(( 1000000 / $(getconf CLK_TCK) ))

      # busy and total CPU time, and nix-daemon's, all in microseconds
      sample() {
        local nix=0 user nice system idle iowait irq softirq steal
        if [[ -r $cg ]]; then
          nix=$(awk '$1 == "usage_usec" { print $2 }' "$cg")
        fi
        read -r _ user nice system idle iowait irq softirq steal _ </proc/stat
        local busy=$(( user + nice + system + irq + softirq + steal ))
        echo "$(( busy * usec_per_tick )) $(( (busy + idle + iowait) * usec_per_tick )) $nix"
      }

      read -r busy1 total1 nix1 < <(sample)
      sleep 2
      read -r busy2 total2 nix2 < <(sample)

      # nix-daemon is socket-activated; if it stopped in between, its
      # counter reset, so count none of its time
      nix=$(( nix2 - nix1 ))
      if (( nix < 0 )); then nix=0; fi
      other=$(( busy2 - busy1 - nix ))
      if (( other < 0 )); then other=0; fi
      total=$(( total2 - total1 ))
      if (( total > 0 )); then echo $(( other * 100 / total )); else echo 0; fi
    '';
  };

  # Rewrites /run/nix-peer-builders/machines with the builders usable now.
  # A builder goes in after two idle checks in a row (so a pause in a game
  # doesn't invite builds) and out at the first busy one.
  nix-peer-builders = pkgs.writeShellApplication {
    name = "nix-peer-builders";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.tailscale
      ts-nc
    ];
    text = ''
      dir=/run/nix-peer-builders
      lines=()
      # host=machines-file-line
      builders=(${lib.escapeShellArgs (map (b: "${b}=${machineLine b}") builders)})

      for spec in "''${builders[@]}"; do
        host=''${spec%%=*}
        line=''${spec#*=}

        if ! ping=$(tailscale ping --c 1 --timeout 2s "$host" 2>&1); then
          state="unreachable"
        elif [[ $ping == *"via DERP"* ]]; then
          state="relayed, not direct"
        elif ! load=$(timeout 8 ts-nc "$host" ${toString loadPort}) || [[ ! $load =~ ^[0-9]+$ ]]; then
          state="no load reading"
        elif (( load >= ${toString busyPercent} )); then
          state="busy ($load% CPU outside Nix)"
        else
          state="idle ($load% CPU outside Nix)"
        fi

        idle=0
        if [[ $state == idle* ]]; then
          idle=$(( $(cat "$dir/$host.idle" 2>/dev/null || echo 0) + 1 ))
        fi
        echo "$idle" >"$dir/$host.idle"

        if (( idle >= 2 )); then
          lines+=("$line")
          use="building there"
        else
          use="building here"
        fi
        if [[ $use != "$(cat "$dir/$host.use" 2>/dev/null || true)" ]]; then
          echo "$host: $state, $use"
          echo "$use" >"$dir/$host.use"
        fi
      done

      new=""
      if (( ''${#lines[@]} > 0 )); then
        new=$(printf '%s\n' "''${lines[@]}")
      fi
      if [[ $new != "$(cat "$dir/machines" 2>/dev/null || true)" ]]; then
        printf '%s\n' "$new" >"$dir/machines.tmp"
        mv "$dir/machines.tmp" "$dir/machines"
      fi
    '';
  };

  # Lix machines file line. Your user's key gets in as your (trusted) user;
  # root reads it here. Same platform and the usual NixOS system features
  # as this host is assumed.
  machineLine =
    builder:
    lib.concatStringsSep " " [
      "ssh-ng://${config.my.user}@ts.${builder}"
      pkgs.stdenv.hostPlatform.system
      "${config.users.users.${config.my.user}.home}/.ssh/id_rsa"
      "4" # builds at once; each uses all its cores
      "1"
      "benchmark,big-parallel,kvm,nixos-test"
      "-"
      "-"
    ];
in
{
  # `ssh ts.<host>`, for every user including root (remote builds)
  programs.ssh = {
    extraConfig = ''
      Host ts.*
        ProxyCommand ${lib.getExe ts-nc} %n %p
      # end the block, or what other modules append would be ts.*-only
      Match all
    '';
    knownHosts = lib.mapAttrs (host: key: {
      hostNames = [
        host
        "ts.${host}"
      ];
      publicKey = key;
    }) hostKeys;
  };

  services.harmonia.cache = {
    enable = true;
    settings.bind = "[::]:${toString cachePort}";
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    cachePort
    loadPort
  ];

  systemd = lib.mkMerge (
    [
      {
        sockets.nix-peer-load = {
          wantedBy = [ "sockets.target" ];
          listenStreams = [ (toString loadPort) ];
          socketConfig.Accept = true;
        };
        services."nix-peer-load@" = {
          description = "Report how busy this machine is, for remote builds";
          serviceConfig = {
            ExecStart = lib.getExe nix-peer-load;
            StandardOutput = "socket";
            DynamicUser = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateNetwork = true;
          };
        };
      }
    ]
    ++ map (peer: {
      sockets."nix-peer-cache-${peer}" = {
        wantedBy = [ "sockets.target" ];
        listenStreams = [ "127.0.0.1:${toString (forwardPort peer)}" ];
        socketConfig.Accept = true;
      };
      services."nix-peer-cache-${peer}@" = {
        description = "Forward to ${peer}'s Nix cache over Tailscale";
        serviceConfig = {
          ExecStart = "${lib.getExe ts-nc} ${peer} ${toString cachePort}";
          StandardInput = "socket";
          DynamicUser = true;
          ProtectSystem = "strict";
          ProtectHome = true;
        };
      };
    }) peers
    ++ lib.optional (builders != [ ]) {
      services.nix-peer-builders = {
        description = "Pick the remote builders that are idle";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe nix-peer-builders;
          RuntimeDirectory = "nix-peer-builders";
          RuntimeDirectoryPreserve = true;
        };
      };
      timers.nix-peer-builders = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnActiveSec = "0";
          OnUnitActiveSec = "15s";
          AccuracySec = "1s";
        };
      };
    }
  );

  nix = {
    # only so NixOS doesn't null `builders`; the machines are ours, not
    # nix.buildMachines
    distributedBuilds = builders != [ ];
    settings = {
      extra-substituters = map (
        peer: "http://127.0.0.1:${toString (forwardPort peer)}?trusted=1&priority=60"
      ) peers;
      # a peer that is off is skipped, not a failed build
      fallback = true;
      # don't wait 5 minutes on a peer that stalls mid-download
      stalled-download-timeout = 30;
    }
    // lib.optionalAttrs (builders != [ ]) {
      builders = "@/run/nix-peer-builders/machines";
      # the builder fetches dependencies from caches itself
      builders-use-substitutes = true;
    };
  }
  // lib.optionalAttrs isBuilder {
    daemonCPUSchedPolicy = "batch";
    daemonIOSchedClass = "idle";
  };
}
