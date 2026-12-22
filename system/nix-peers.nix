# The hosts share their Nix stores over Tailscale, and a host can hand its
# builds to another one while that one is idle.
#
# Binary cache: every host serves its store with harmonia on the tailnet.
# Each host reaches the others' through a local port (127.0.0.1:<port>) that
# forwards over `tailscale nc`, so no Tailscale address or domain is written
# here. Each host signs what it serves with its own key, made at first boot
# (nix-peer-cache-key); the others trust the public keys in cache-keys.nix,
# and use a peer's cache only once its key is there. The daemon also signs
# every path it builds with that key, so a `nix copy --to ssh-ng://ts.<peer>`
# of a local build is accepted too (harmonia signs only what it serves).
# When the peer is off, the forwarder answers HTTP 421, which Lix neither
# retries nor caches as "missing": with `fallback` it just skips that cache
# for a minute.
#
# Remote builds: a host listed in flake.nix's `remoteBuilders` checks its
# builders every 15s, or every 60s on battery (nix-peer-builders), and at once
# when the bar's switch is flipped. A builder is used only while it
# answers over a direct (not relayed) path and less than `busyPercent` of its
# CPU goes to things other than Nix, i.e. nobody is gaming or compiling on
# it. Builds run in its nix-daemon (ssh-ng forwards there), so the builds we
# send it don't count as busy. Lix rereads the machines file for every
# derivation. An unavailable builder stays in the file, marked with a feature
# no derivation asks for: an empty file would make Lix stop asking the build
# hook for the rest of that `nix` run. Builds already running on a builder
# finish there, at idle CPU priority so they yield to whoever is using it.
# Builders are desktops, which don't suspend on their own (see lock.nix).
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
  cacheKeys = import ./cache-keys.nix;
  # peers whose cache we can check, so use
  cachePeers = lib.filter (peer: cacheKeys ? ${peer}) peers;
  cacheKeyDir = "/var/lib/nix-peer-cache";
  # While this file exists, this host leaves the others alone: no remote
  # builds, no downloads from their caches (to save a metered connection).
  # The main user owns the directory, so the bar toggles it without sudo.
  offFlag = "/var/lib/nix-peer-use/off";

  cachePort = 5000; # harmonia
  loadPort = 5001; # nix-peer-load
  # 127.0.0.1 port that forwards to a peer's cache, fixed per host
  forwardPort = peer: 5100 + lib.lists.findFirstIndex (h: h == peer) null hosts;

  # Flips the switch by itself: off when the connection becomes metered (a
  # phone hotspot, or one marked with `nmcli connection modify NAME
  # connection.metered yes`), and on again once on one that isn't. Only
  # changes count, and only what it switched off itself comes back on, so the
  # switch in the bar always has the last word.
  nix-peer-metered = pkgs.writeShellApplication {
    name = "nix-peer-metered";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.glib # gdbus
      pkgs.systemd # busctl
    ];
    text = ''
      nm=(org.freedesktop.NetworkManager /org/freedesktop/NetworkManager)
      seen=$RUNTIME_DIRECTORY/metered # yes | no, as last acted on

      check() {
        local now
        # NMMetered: 1 yes, 2 no, 3 and 4 the same but guessed, 0 no idea
        # (not connected: wait for the next connection)
        case $(busctl get-property "''${nm[@]}" "''${nm[0]}" Metered 2>/dev/null) in
          "u 1" | "u 3") now=yes ;;
          "u 2" | "u 4") now=no ;;
          *) return 0 ;;
        esac
        if [[ $now == "$(cat "$seen" 2>/dev/null)" ]]; then return 0; fi
        echo "$now" >"$seen"
        if [[ $now == yes && ! -e ${offFlag} ]]; then
          echo metered >${offFlag}
          echo "metered connection: leaving the other hosts alone"
        elif [[ $now == no && $(cat ${offFlag} 2>/dev/null) == metered ]]; then
          rm -f ${offFlag}
          echo "unmetered connection: using the other hosts again"
        fi
      }

      check
      while IFS= read -r line; do
        if [[ $line == *"'Metered'"* ]]; then check; fi
      done < <(gdbus monitor --system --dest "''${nm[0]}" --object-path "''${nm[1]}")
    '';
  };

  busyPercent = 30; # of all CPUs, in use outside Nix

  # ts-ping HOST: succeeds when HOST is a node of this tailnet and answers,
  # directly or through a relay; prints how it answered. Up to 3 tries: a
  # single ping can be lost while Tailscale switches path (LAN to internet,
  # say), which made a working peer look gone.
  ts-ping = pkgs.writeShellApplication {
    name = "ts-ping";
    runtimeInputs = [ pkgs.tailscale ];
    text = ''
      for try in 1 2 3; do
        if tailscale ping --c 1 --until-direct=false --timeout 2s "$1"; then exit 0; fi
        if (( try == 3 )); then exit 1; fi
      done
    '';
  };
  tsPing = ''ts-ping "$host"'';

  # ts-nc HOST PORT: a byte stream to HOST:PORT over Tailscale, for ssh's
  # ProxyCommand. HOST may carry the "ts." prefix. Fails at once when HOST
  # does not answer, instead of hanging on a peer that is asleep.
  ts-nc = pkgs.writeShellApplication {
    name = "ts-nc";
    runtimeInputs = [
      pkgs.tailscale
      ts-ping
    ];
    text = ''
      host=''${1#ts.}
      port=$2
      if ! ${tsPing} >/dev/null 2>&1; then
        echo "ts-nc: $host is not answering over Tailscale" >&2
        exit 1
      fi
      exec tailscale nc "$host" "$port"
    '';
  };

  # nix-peer-cache-forward HOST PORT, on a socket-activated connection:
  # relays it to HOST:PORT over Tailscale, or answers 421 if HOST is off.
  nix-peer-cache-forward = pkgs.writeShellApplication {
    name = "nix-peer-cache-forward";
    runtimeInputs = [
      pkgs.tailscale
      ts-ping
    ];
    text = ''
      host=$1
      port=$2
      if [[ -e ${offFlag} ]]; then
        echo "peers are turned off here (${offFlag}); skipping $host's cache" >&2
      elif ${tsPing} >/dev/null 2>&1; then
        exec tailscale nc "$host" "$port"
      else
        echo "$host is not answering over Tailscale; skipping its cache" >&2
      fi
      # read the request first, so closing doesn't reset the connection
      # before Lix has read the reply
      while IFS= read -r -t 2 line && [[ -n ''${line%$'\r'} ]]; do :; done
      printf 'HTTP/1.1 421 Peer Not Answering\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
    '';
  };

  # Prints the share (0-100) of this machine's CPU time, over 2 seconds,
  # spent outside nix-daemon: what a person here is doing. Lix runs a
  # nix-daemon@ instance per connection, in system-nix\x2ddaemon.slice.
  nix-peer-load = pkgs.writeShellApplication {
    name = "nix-peer-load";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.getconf
    ];
    text = ''
      cgroups=(
        '/sys/fs/cgroup/system.slice/system-nix\x2ddaemon.slice/cpu.stat'
        /sys/fs/cgroup/system.slice/nix-daemon.service/cpu.stat
      )
      usec_per_tick=$(( 1000000 / $(getconf CLK_TCK) ))

      # busy and total CPU time, and nix-daemon's, all in microseconds
      sample() {
        local nix=0 cg usage user nice system idle iowait irq softirq steal
        for cg in "''${cgroups[@]}"; do
          if [[ -r $cg ]]; then
            usage=$(awk '$1 == "usage_usec" { print $2 }' "$cg")
            nix=$(( nix + usage ))
          fi
        done
        read -r _ user nice system idle iowait irq softirq steal _ </proc/stat
        local busy=$(( user + nice + system + irq + softirq + steal ))
        echo "$(( busy * usec_per_tick )) $(( (busy + idle + iowait) * usec_per_tick )) $nix"
      }

      read -r busy1 total1 nix1 < <(sample)
      sleep 2
      read -r busy2 total2 nix2 < <(sample)

      # the slice goes away when no daemon instance is left, resetting its
      # counter; then count none of the daemon's time
      nix=$(( nix2 - nix1 ))
      if (( nix < 0 )); then nix=0; fi
      other=$(( busy2 - busy1 - nix ))
      if (( other < 0 )); then other=0; fi
      total=$(( total2 - total1 ))
      if (( total > 0 )); then echo $(( other * 100 / total )); else echo 0; fi
    '';
  };

  # Rewrites /run/nix-peer-builders/machines. A builder becomes usable after
  # two idle checks in a row (so a pause in a game doesn't invite builds)
  # and unusable at the first check that isn't idle. One check per run;
  # nix-peer-builders-loop repeats it.
  nix-peer-builders = pkgs.writeShellApplication {
    name = "nix-peer-builders";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.tailscale
      ts-nc
      ts-ping
    ];
    text = ''
      dir=/run/nix-peer-builders
      lines=()
      # host=usable-line=unusable-line
      builders=(${
        lib.escapeShellArgs (map (b: "${b}=${machineLine b "-"}=${machineLine b unusable}") builders)
      })

      for spec in "''${builders[@]}"; do
        IFS='=' read -r host usable unusable <<<"$spec"

        if [[ -e ${offFlag} ]]; then
          state="turned off here"
        elif ! ping=$(${tsPing} 2>&1); then
          state="not answering"
        elif [[ $ping == *"via DERP("* || $ping == *"via peer-relay("* ]]; then
          state="relayed, not direct"
        # stdin stays open: tailscale nc quits at EOF on either side, which
        # would be before the 2s reading arrives
        elif ! load=$(timeout 8 ts-nc "$host" ${toString loadPort} < <(sleep 9)) \
          || [[ ! $load =~ ^[0-9]+$ ]]; then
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
          lines+=("$usable")
          use="building there"
        else
          lines+=("$unusable")
          use="building here"
        fi
        if [[ $use != "$(cat "$dir/$host.use" 2>/dev/null || true)" ]]; then
          echo "$host: $state, $use"
          echo "$use" >"$dir/$host.use"
        fi
      done

      new=$(printf '%s\n' "''${lines[@]}")
      if [[ $new != "$(cat "$dir/machines" 2>/dev/null || true)" ]]; then
        printf '%s\n' "$new" >"$dir/machines.tmp"
        mv "$dir/machines.tmp" "$dir/machines"
      fi
    '';
  };

  # The service: a loop rather than a timer, to keep three lines per check out
  # of the journal.
  nix-peer-builders-loop = pkgs.writeShellApplication {
    name = "nix-peer-builders-loop";
    runtimeInputs = [
      pkgs.coreutils
      nix-peer-builders
    ];
    text = ''
      on_battery() {
        local supply type online battery=1
        for supply in /sys/class/power_supply/*; do
          [[ -r $supply/type && -r $supply/online ]] || continue
          read -r type <"$supply/type"
          read -r online <"$supply/online"
          # a desktop has no Mains entry, and no battery to spare either
          if [[ $type == Mains ]]; then
            if [[ $online == 1 ]]; then return 1; fi
            battery=0
          fi
        done
        return "$battery"
      }
      switch() { if [[ -e ${offFlag} ]]; then echo off; else echo on; fi; }

      while :; do
        before=$(switch)
        nix-peer-builders || echo "the check failed; trying again" >&2
        interval=15
        if on_battery; then interval=60; fi
        for (( waited = 0; waited < interval; waited += 5 )); do
          sleep 5
          if [[ $(switch) != "$before" ]]; then break; fi
        done
      done
    '';
  };

  # Mandatory feature that no derivation asks for: Lix declines the builder
  # for each build, without giving up on the build hook.
  unusable = "nix-peer-unusable";

  # Lix machines file line. Your user's key gets in as your (trusted) user;
  # root reads it here. Same platform and the usual NixOS system features as
  # this host are assumed.
  machineLine =
    builder: mandatory:
    lib.concatStringsSep " " [
      "ssh-ng://${config.my.user}@ts.${builder}"
      pkgs.stdenv.hostPlatform.system
      "${config.users.users.${config.my.user}.home}/.ssh/id_rsa"
      "4" # builds at once; each uses all its cores
      "1"
      "benchmark,big-parallel,kvm,nixos-test"
      mandatory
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
    signKeyPaths = [ "${cacheKeyDir}/secret" ];
  };

  # tailscaled's own firewall rules already let tailnet traffic in, so these
  # only matter if that ever changes; the LAN never sees these ports.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    cachePort
    loadPort
  ];

  systemd = lib.mkMerge (
    [
      {
        tmpfiles.rules = [ "d ${dirOf offFlag} 0755 ${config.my.user} users -" ];
        services.nix-peer-metered = {
          description = "Leave the other hosts alone on a metered connection";
          wantedBy = [ "multi-user.target" ];
          after = [ "NetworkManager.service" ];
          serviceConfig = {
            ExecStart = lib.getExe nix-peer-metered;
            User = config.my.user; # who owns the switch
            RuntimeDirectory = "nix-peer-metered";
            RuntimeDirectoryPreserve = "yes";
            Restart = "always";
            RestartSec = 5;
          };
        };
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
            StandardError = "journal";
            CollectMode = "inactive-or-failed";
            DynamicUser = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateNetwork = true;
          };
        };
      }
    ]
    ++ [
      {
        # this host's cache signing key, made once; the secret stays here
        services.nix-peer-cache-key = {
          description = "Make this host's Nix cache signing key";
          # at boot, not only when harmonia first gets a request: until its
          # public key is in cache-keys.nix, nobody asks
          wantedBy = [ "multi-user.target" ];
          requiredBy = [ "harmonia.service" ];
          before = [ "harmonia.service" ];
          unitConfig.ConditionPathExists = "!${cacheKeyDir}/secret";
          path = [ config.nix.package ];
          script = ''
            umask 077
            nix-store --generate-binary-cache-key ${hostName}-peer-1 \
              ${cacheKeyDir}/secret.tmp ${cacheKeyDir}/public
            chmod 644 ${cacheKeyDir}/public
            mv ${cacheKeyDir}/secret.tmp ${cacheKeyDir}/secret
          '';
          serviceConfig = {
            Type = "oneshot";
            StateDirectory = "nix-peer-cache";
            StateDirectoryMode = "0755";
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
          ExecStart = "${lib.getExe nix-peer-cache-forward} ${peer} ${toString cachePort}";
          StandardInput = "socket";
          StandardOutput = "socket";
          StandardError = "journal";
          CollectMode = "inactive-or-failed";
          DynamicUser = true;
          ProtectSystem = "strict";
          ProtectHome = true;
        };
      };
    }) cachePeers
    ++ lib.optional (builders != [ ]) {
      services.nix-peer-builders = {
        description = "Pick the remote builders that are idle";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = lib.getExe nix-peer-builders-loop;
          Restart = "always";
          RestartSec = 10;
          RuntimeDirectory = "nix-peer-builders";
          RuntimeDirectoryPreserve = true;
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
        peer: "http://127.0.0.1:${toString (forwardPort peer)}?priority=60"
      ) cachePeers;
      extra-trusted-public-keys = map (peer: cacheKeys.${peer}) cachePeers;
      # sign local builds, so they pass the peers' signature check however
      # they get there (nix copy, copy-closure), not only through harmonia
      # (on a fresh install, builds before nix-peer-cache-key has run at the
      # first boot fail to sign: it runs early in multi-user.target)
      secret-key-files = [ "${cacheKeyDir}/secret" ];
      # a peer that is off is skipped, not a failed build. Also applies to
      # the public caches: a failed download there means building instead.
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
    # builds yield the CPU to anything else; the IO class only has an effect
    # with an IO scheduler other than "none"
    daemonCPUSchedPolicy = "idle";
    daemonIOSchedClass = "idle";
  };
}
