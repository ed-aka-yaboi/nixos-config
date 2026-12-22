# Status bar: eww (replaces waybar).
#
#   eww.yuck   widgets and layout; every @…@ placeholder in it is replaced with the
#              store path of the matching script below
#   eww.scss   styling; the stylix palette is prepended as $base00..$base0F
#   scripts/   data sources and click actions, one writeShellApplication
#              each (so they are shellchecked at build time and carry their
#              own PATH)
#
# The eww-bar user service owns the eww daemon and keeps one bar open per
# monitor. battery-notify sends the low battery warning; UPower hibernates.
#
# Every `eww open` passes --no-daemonize. Without it, a client that gets no
# reply from the daemon within 100ms starts a second daemon of its own, with
# its own copy of the window (see open_bar in scripts/bar.sh).
#
# AI progress: `claude-progress` puts long-running work up as progress bars on
# the bar of every host in flake.nix's aiMasters, from whichever host it runs
# on. The claude-progress-sync service keeps the masters current.
#
# Claude usage: Claude Code's status line input carries the plan rate limits,
# so `claude-statusline` (installed below) caches them for the bar and prints
# Claude Code's status line. Activation points Claude Code at it (see
# home.activation.claudeStatusline).
{
  config,
  osConfig,
  lib,
  pkgs,
  hosts,
  aiMasters,
  ...
}:
let
  inherit (lib) getExe;

  eww = config.programs.eww.package;
  hyprland = config.wayland.windowManager.hyprland.package; # for hyprctl

  script =
    name: runtimeInputs:
    pkgs.writeShellApplication {
      inherit name runtimeInputs;
      text = builtins.readFile (./scripts + "/${name}.sh");
    };

  # Each dropdown's width in px: the yuck draws it this wide, and popup.sh
  # centres it under the pointer with the same number.
  dropdownWidth = {
    calendar = 360;
    wifi-menu = 400;
    bt-menu = 340;
    audio-menu = 360;
    idle-menu = 420;
    brightness-menu = 300;
    claude-menu = 360;
    progress-menu = 420;
  };

  scripts = rec {
    workspaces = script "workspaces" [
      hyprland
      pkgs.jq
      pkgs.socat
    ];
    window = script "window" [
      hyprland
      pkgs.jq
      pkgs.socat
    ];
    volume = script "volume" [
      pkgs.wireplumber
      pkgs.pulseaudio
      pkgs.coreutils
    ];
    brightness = script "brightness" [
      pkgs.brightnessctl
      pkgs.coreutils
    ];
    battery = script "battery" [ pkgs.jq ];
    peers = pkgs.writeShellApplication {
      name = "peers";
      runtimeInputs = [
        pkgs.jq
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.procps
        pkgs.systemd
        pkgs.tailscale
      ];
      runtimeEnv.PEERS = lib.concatStringsSep " " (lib.remove osConfig.networking.hostName hosts);
      text = builtins.readFile ./scripts/peers.sh;
    };
    health = script "health" [
      powermenu
      pkgs.jq
      pkgs.coreutils
      pkgs.less
      pkgs.systemd
      pkgs.uwsm
    ];
    dnd = script "dnd" [
      eww
      config.services.dunst.package
      pkgs.jq
      pkgs.coreutils
    ];
    # work-host comes from the profile on PATH, as in claude-ask-hook
    sessions = pkgs.writeShellApplication {
      name = "sessions";
      runtimeInputs = [
        pkgs.jq
        pkgs.coreutils
        pkgs.openssh
        pkgs.uwsm
      ];
      runtimeEnv = {
        HOSTS = lib.concatStringsSep " " hosts;
        THIS_HOST = osConfig.networking.hostName;
        WORK = "${config.home.profileDirectory}/bin/work";
      };
      text = builtins.readFile ./scripts/sessions.sh;
    };
    tailtop = pkgs.writeShellApplication {
      name = "tailtop";
      runtimeInputs = [
        eww
        popup
        pkgs.jq
        pkgs.bash
        pkgs.coreutils
        pkgs.gawk
        pkgs.gnugrep
        pkgs.procps
        pkgs.openssh
      ];
      runtimeEnv = {
        HOSTS = lib.concatStringsSep " " hosts;
        THIS_HOST = osConfig.networking.hostName;
        HOST_STATS = "${./scripts/host-stats.sh}";
      };
      text = builtins.readFile ./scripts/tailtop.sh;
    };
    network = script "network" [
      pkgs.networkmanager
      pkgs.jq
      pkgs.gnugrep
      pkgs.coreutils
    ];
    bluetooth = script "bluetooth" [
      pkgs.bluez
      pkgs.jq
      pkgs.gnused
      pkgs.util-linux
      eww
    ];
    wifi-menu = script "wifi-menu" [
      pkgs.networkmanager
      pkgs.jq
      pkgs.gawk
      pkgs.gnugrep
      pkgs.coreutils
      pkgs.util-linux
      eww
    ];
    bt-menu = script "bt-menu" [
      bluetooth
      pkgs.bluez
      pkgs.jq
      pkgs.gawk
      pkgs.gnused
      pkgs.gnugrep
      pkgs.coreutils
      pkgs.util-linux
      eww
    ];
    audio-menu = script "audio-menu" [
      pkgs.pulseaudio
      pkgs.wireplumber
      pkgs.jq
      pkgs.coreutils
    ];
    popup = pkgs.writeShellApplication {
      name = "popup";
      runtimeInputs = [
        wifi-menu
        hyprland
        pkgs.jq
        pkgs.gawk
        pkgs.util-linux
        pkgs.coreutils
        eww
      ];
      runtimeEnv.DROPDOWN_WIDTH = dropdownWidth;
      text = builtins.readFile ./scripts/popup.sh;
    };
    idle = script "idle" [
      pkgs.systemd
      pkgs.jq
      pkgs.coreutils
      pkgs.libnotify
      eww
    ];
    claude = script "claude-usage" [ pkgs.jq ];
    claude-statusline = script "claude-statusline" [
      pkgs.jq
      pkgs.coreutils
    ];
    claude-ask = script "claude-ask" [
      eww
      hyprland
      pkgs.jq
      pkgs.coreutils
      pkgs.util-linux
      pkgs.systemd # Hyprland's environment, when run over ssh
    ];
    claude-progress = pkgs.writeShellApplication {
      name = "claude-progress";
      runtimeInputs = [
        pkgs.jq
        pkgs.coreutils
        pkgs.gnused
        pkgs.gawk # run's output filter
        pkgs.findutils
        pkgs.util-linux # flock, setsid
        pkgs.inotify-tools
        pkgs.openssh # to the other masters, as ts.<host>
      ];
      runtimeEnv = {
        THIS_HOST = osConfig.networking.hostName;
        AI_MASTERS = lib.concatStringsSep " " aiMasters;
      };
      text = builtins.readFile ./scripts/claude-progress.sh;
    };
    # work-host (home/work-sessions) comes from the profile on PATH: outside
    # a work session it isn't needed
    claude-ask-hook = pkgs.writeShellApplication {
      name = "claude-ask-hook";
      runtimeInputs = [
        claude-ask
        hyprland
        pkgs.jq
        pkgs.coreutils
        pkgs.findutils
        pkgs.gnugrep
        pkgs.openssh # to ask on a master's screen, as ts.<host>
        pkgs.tailscale # is it there at all, when ssh fails
      ];
      runtimeEnv.AI_MASTERS = lib.concatStringsSep " " aiMasters;
      text = builtins.readFile ./scripts/claude-ask-hook.sh;
    };
    battery-notify = script "battery-notify" [
      battery
      pkgs.jq
      pkgs.libnotify
      pkgs.coreutils
    ];
    bar = script "bar" [
      eww
      hyprland
      pkgs.jq
      pkgs.socat
      pkgs.coreutils
    ];
    powermenu = script "powermenu" [
      claude-progress # is anything running?
      eww
      hyprland
      pkgs.jq
      pkgs.gnugrep
      pkgs.coreutils
      pkgs.systemd
      pkgs.uwsm
    ];
    monmenu = script "monmenu" [
      eww
      hyprland
      pkgs.jq
      pkgs.gnugrep
      pkgs.libnotify
    ];
  };

  yuck = pkgs.replaceVars ./eww.yuck (
    {
      eww = getExe eww;
      workspaces = getExe scripts.workspaces;
      window = getExe scripts.window;
      volume = getExe scripts.volume;
      brightness = getExe scripts.brightness;
      battery = getExe scripts.battery;
      network = getExe scripts.network;
      bluetooth = getExe scripts.bluetooth;
      idle = getExe scripts.idle;
      peers = getExe scripts.peers;
      claude = getExe scripts.claude;
      health = getExe scripts.health;
      dnd = getExe scripts.dnd;
      sessions = getExe scripts.sessions;
      tailtop = getExe scripts.tailtop;
      # JSON in a yuck string
      tailnet-hosts = builtins.toJSON (builtins.toJSON hosts);
      wifi-menu = getExe scripts.wifi-menu;
      bt-menu = getExe scripts.bt-menu;
      popup = getExe scripts.popup;
      audio-menu = getExe scripts.audio-menu;
      claude-ask = getExe scripts.claude-ask;
      claude-progress = getExe scripts.claude-progress;
      powermenu = getExe scripts.powermenu;
      monmenu = getExe scripts.monmenu;
    }
    // lib.mapAttrs' (name: px: lib.nameValuePair "${name}-width" (toString px)) dropdownWidth
  );

  colors = config.lib.stylix.colors.withHashtag;
  palette = lib.concatMapStrings (n: "$" + n + ": ${colors.${n}};\n") [
    "base00"
    "base01"
    "base02"
    "base03"
    "base04"
    "base05"
    "base06"
    "base07"
    "base08"
    "base09"
    "base0A"
    "base0B"
    "base0C"
    "base0D"
    "base0E"
    "base0F"
  ];
  scss = pkgs.writeText "eww.scss" (
    ''
      ${palette}
      $mono: "${config.stylix.fonts.monospace.name}";
      $font-size: ${toString config.stylix.fonts.sizes.desktop}pt;
    ''
    + builtins.readFile ./eww.scss
  );

  # ~/.config/eww is this whole directory, so the daemon and every `eww`
  # command in the yuck agree on the config dir (and so on the socket).
  ewwConfig = pkgs.linkFarm "eww-config" {
    "eww.yuck" = yuck;
    "eww.scss" = scss;
  };

  graphical = "graphical-session.target";

  claudeStatusLine = {
    type = "command";
    # profile path, not the store path: stable across rebuilds
    command = "${config.home.profileDirectory}/bin/claude-statusline";
    refreshInterval = 60;
  };

  # Claude Code's multiple-choice questions (AskUserQuestion) pop up as
  # claude-ask cards when the user isn't at a terminal: here, or in a work
  # session on the AI master attached to it; see claude-ask-hook.
  claudeAskHook = {
    matcher = "AskUserQuestion";
    hooks = [
      {
        type = "command";
        # profile path, not the store path: stable across rebuilds
        command = "${config.home.profileDirectory}/bin/claude-ask-hook";
        timeout = 1300; # up to 4 questions x 300s each
      }
    ];
  };
in
{
  assertions = [
    {
      assertion = lib.all (m: lib.elem m hosts) aiMasters;
      message = "flake.nix: every host in aiMasters must be in hosts";
    }
  ];

  programs.eww.enable = true;
  xdg.configFile."eww".source = ewwConfig;

  home = {
    packages = with pkgs; [
      pavucontrol # middle-click volume
      blueman # middle-click bluetooth (fallback for PIN pairing)
      networkmanagerapplet # middle-click network (nm-connection-editor)
      scripts.claude-statusline
      scripts.claude-ask # `claude-ask QUESTION OPTION...` for Claude sessions
      scripts.claude-ask-hook
      scripts.claude-progress # long-running work as progress bars on the masters' bars
      scripts.brightness # the brightness keys (hyprland.fnl)
      scripts.powermenu # Super+Escape (hyprland.fnl)
      scripts.tailtop # Escape closes it (hyprland.fnl)
      scripts.monmenu # Super+M (hyprland.fnl)
    ];

    activation = {
      # Claude Code owns ~/.claude/settings.json (it writes /model, /effort, ...
      # there), so managing the file would make it read-only. Merge just the
      # statusLine key in instead, leaving everything else alone.
      claudeStatusline = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        settings="$HOME/.claude/settings.json"
        statusLine=${lib.escapeShellArg (builtins.toJSON claudeStatusLine)}
        jq() { ${lib.getExe pkgs.jq} "$@"; }
        run mkdir -p "$HOME/.claude"
        if [[ ! -e $settings ]]; then
          run sh -c 'echo "{}" > "$1"' _ "$settings"
        fi
        if ! jq -e --argjson sl "$statusLine" '.statusLine == $sl' "$settings" >/dev/null 2>&1; then
          tmp=$(mktemp "$settings.XXXXXX")
          if jq --argjson sl "$statusLine" '.statusLine = $sl' "$settings" >"$tmp"; then
            chmod --reference="$settings" "$tmp"
            run mv "$tmp" "$settings"
            rm -f "$tmp" # only still there in dry-run mode
          else
            rm -f "$tmp"
            warnEcho "$settings isn't valid JSON; not setting Claude Code's statusLine"
          fi
        fi
      '';

      # Same merge for the AskUserQuestion hook: replace our entry in
      # hooks.PreToolUse (matched by command), keep every other hook as it is.
      claudeAskHook = lib.hm.dag.entryAfter [ "claudeStatusline" ] ''
        settings="$HOME/.claude/settings.json"
        hook=${lib.escapeShellArg (builtins.toJSON claudeAskHook)}
        jq() { ${lib.getExe pkgs.jq} "$@"; }
        if [[ -e $settings ]]; then
          if merged=$(jq --argjson h "$hook" '(.hooks.PreToolUse // []) as $pre
              | .hooks.PreToolUse = ([$pre[] | select(all(.hooks[]?; .command != $h.hooks[0].command))] + [$h])' \
              "$settings" 2>/dev/null); then
            if ! jq -e --argjson merged "$merged" '. == $merged' "$settings" >/dev/null; then
              tmp=$(mktemp "$settings.XXXXXX")
              printf '%s\n' "$merged" >"$tmp"
              chmod --reference="$settings" "$tmp"
              run mv "$tmp" "$settings"
              rm -f "$tmp" # only still there in dry-run mode
            fi
          else
            warnEcho "$settings isn't valid JSON; not adding the claude-ask hook"
          fi
        fi
      '';
    };
  };

  systemd.user.services.eww-bar = {
    Unit = {
      Description = "eww status bar";
      PartOf = [ graphical ];
      After = [ graphical ];
      X-Restart-Triggers = [ "${ewwConfig}" ];
    };
    Service = {
      ExecStart = getExe scripts.bar;
      Restart = "always";
      RestartSec = 2;
    };
    Install.WantedBy = [ graphical ];
  };

  # Every minute: ends tasks whose owner is gone, drops finished ones, and
  # resends this host's tasks to the masters (one that was asleep catches
  # up). A loop rather than a timer, to keep a line a minute out of the
  # journal.
  systemd.user.services.claude-progress-sync = {
    Unit.Description = "Send this host's AI task progress to the AI masters";
    Service = {
      ExecStart = "${getExe scripts.claude-progress} sync --loop";
      Restart = "always";
      RestartSec = 10;
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.services.battery-notify = lib.mkIf config.my.hasBattery {
    Unit = {
      Description = "Low battery notification";
      PartOf = [ graphical ];
      After = [ graphical ];
    };
    Service = {
      ExecStart = getExe scripts.battery-notify;
      # the thresholds UPower uses (system/configuration.nix): warn at "low",
      # it hibernates at "action"
      Environment = with osConfig.services.upower; [
        "BATTERY_LOW_AT=${toString percentageLow}"
        "BATTERY_HIBERNATE_AT=${toString percentageAction}"
      ];
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install.WantedBy = [ graphical ];
  };
}
