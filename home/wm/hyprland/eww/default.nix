# Status bar: eww.
#
#   eww.yuck   widgets and layout; its @…@ placeholders are filled in below: the
#              scripts' store paths, the dropdown widths and the host list
#   eww.scss   styling; the stylix palette is prepended as $base00..$base0F
#   scripts/   data sources and click actions, one writeShellApplication
#              each (so they are shellchecked at build time and carry their
#              own PATH). host-stats.sh is the exception: it is sent to the
#              other hosts as text, and shellchecked on its own
#
# The eww-bar user service owns the eww daemon and keeps one bar open per
# monitor. battery-notify sends the low battery warning; UPower hibernates.
#
# Every `eww open` passes --no-daemonize. Without it, a client that gets no
# reply from the daemon within 100ms starts a second daemon of its own, with
# its own copy of the window (see open_bar in scripts/bar.sh).
#
# AI questions: `claude-ask FORM` shows a card with text, pictures, charts and
# inputs on the screen the user is at (an AI master's, over ssh, in a work
# session), queued with every other session's; the AskUserQuestion hook
# (claude-ask-hook) uses it too. scripts/claude-ask.sh has the details.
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

  colors = config.lib.stylix.colors.withHashtag;
  base16 = [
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

  mergeClaudeSettings = import ../../../claude/merge-settings.nix { inherit lib pkgs; };

  scriptWith =
    name: runtimeInputs: runtimeEnv:
    pkgs.writeShellApplication {
      inherit name runtimeInputs runtimeEnv;
      text = builtins.readFile (./scripts + "/${name}.sh");
    };
  script = name: runtimeInputs: scriptWith name runtimeInputs { };

  hostStats = pkgs.runCommand "host-stats.sh" { nativeBuildInputs = [ pkgs.shellcheck-minimal ]; } ''
    shellcheck -s bash ${./scripts/host-stats.sh}
    cp ${./scripts/host-stats.sh} $out
  '';

  # This host first, as tailtop.sh lists them.
  tailnetHosts = lib.unique ([ osConfig.networking.hostName ] ++ hosts);

  # One host's width in px in the tailnet monitor; tailtop.sh works out from it
  # how many fit next to each other.
  hostWidth = 640;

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
    throttle = script "throttle" [ ];
    open-window = script "open-window" [
      eww
      pkgs.gnugrep
      pkgs.coreutils
    ];
    workspaces = script "workspaces" [
      throttle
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
      throttle
      pkgs.wireplumber
      pkgs.pulseaudio
      pkgs.coreutils
    ];
    brightness = script "brightness" [
      throttle
      pkgs.brightnessctl
      pkgs.coreutils
    ];
    battery = script "battery" [ pkgs.jq ];
    peers = scriptWith "peers" [
      pkgs.jq
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.procps
      pkgs.systemd
      pkgs.tailscale
    ] { PEERS = lib.concatStringsSep " " (lib.remove osConfig.networking.hostName hosts); };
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
    # work-host comes from the profile on PATH, as in claude-ask
    sessions =
      scriptWith "sessions"
        [
          pkgs.jq
          pkgs.coreutils
          pkgs.openssh
          pkgs.uwsm
        ]
        {
          HOSTS = lib.concatStringsSep " " hosts;
          THIS_HOST = osConfig.networking.hostName;
          WORK = "${config.home.profileDirectory}/bin/work";
        };
    tailtop =
      scriptWith "tailtop"
        [
          eww
          hyprland
          open-window
          popup
          pkgs.tailscale
          pkgs.jq
          pkgs.bash
          pkgs.coreutils
          pkgs.gawk
          pkgs.gnugrep
          pkgs.procps
          pkgs.openssh
        ]
        {
          HOSTS = lib.concatStringsSep " " tailnetHosts;
          THIS_HOST = osConfig.networking.hostName;
          HOST_STATS = "${hostStats}";
          CELL_WIDTH = hostWidth;
        };
    fans = scriptWith "fans" [
      eww
      pkgs.jq
      pkgs.bash
      pkgs.coreutils
      pkgs.libnotify
      pkgs.openssh
    ] { THIS_HOST = osConfig.networking.hostName; };
    network = script "network" [
      pkgs.networkmanager
      pkgs.jq
      pkgs.gnugrep
      pkgs.coreutils
    ];
    bluetooth = script "bluetooth" [
      pkgs.bluez
      pkgs.jq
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
    popup = scriptWith "popup" [
      open-window
      wifi-menu
      hyprland
      pkgs.jq
      pkgs.gawk
      pkgs.util-linux
      pkgs.coreutils
      eww
    ] { DROPDOWN_WIDTH = dropdownWidth; };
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
    # checks a claude-ask form and renders its text and pictures for the
    # card, with the bar's colours and font
    claude-ask-prepare = pkgs.writeShellApplication {
      name = "claude-ask-prepare";
      runtimeInputs = [
        pkgs.vega-lite # vl2svg
        pkgs.vega-cli # vg2svg
        pkgs.graphviz
        pkgs.librsvg # rsvg-convert
      ];
      runtimeEnv.CLAUDE_ASK_THEME = pkgs.writeText "claude-ask-theme.json" (
        builtins.toJSON (
          lib.genAttrs base16 (n: colors.${n}) // { font = config.stylix.fonts.monospace.name; }
        )
      );
      text = ''
        exec ${
          pkgs.writers.writePython3Bin "claude-ask-prepare" {
            libraries = ps: [
              ps.pygments
              ps.pillow
            ];
          } (builtins.readFile ./scripts/claude-ask-prepare.py)
        }/bin/claude-ask-prepare "$@"
      '';
    };
    # work-host (home/work-sessions) comes from the profile on PATH: outside
    # a work session it isn't needed
    claude-ask = scriptWith "claude-ask" [
      claude-ask-prepare
      eww
      hyprland
      pkgs.jq
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
      pkgs.util-linux # flock
      pkgs.inotify-tools
      pkgs.systemd # Hyprland's environment, when run over ssh
      pkgs.openssh # to show it on a master's screen, as ts.<host>
      pkgs.tailscale # is it there at all, when ssh fails
    ] { AI_MASTERS = lib.concatStringsSep " " aiMasters; };
    claude-progress =
      scriptWith "claude-progress"
        [
          pkgs.jq
          pkgs.coreutils
          pkgs.gnused
          pkgs.gawk # run's output filter
          pkgs.findutils
          pkgs.util-linux # flock, setsid
          pkgs.inotify-tools
          pkgs.openssh # to the other masters, as ts.<host>
        ]
        {
          THIS_HOST = osConfig.networking.hostName;
          AI_MASTERS = lib.concatStringsSep " " aiMasters;
        };
    claude-ask-hook = script "claude-ask-hook" [
      claude-ask
      pkgs.jq
      pkgs.coreutils
      pkgs.gnused
    ];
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
      open-window
      eww
      hyprland
      pkgs.jq
      pkgs.gnugrep
      pkgs.coreutils
      pkgs.systemd
      pkgs.uwsm
    ];
    monmenu = script "monmenu" [
      open-window
      eww
      hyprland
      pkgs.jq
      pkgs.gnugrep
      pkgs.libnotify
    ];
  };

  yuck = pkgs.replaceVars ./eww.yuck (
    lib.mapAttrs (_: getExe) {
      inherit eww;
      inherit (scripts)
        workspaces
        window
        volume
        brightness
        battery
        network
        bluetooth
        idle
        peers
        claude
        health
        dnd
        sessions
        tailtop
        fans
        wifi-menu
        bt-menu
        popup
        audio-menu
        claude-ask
        claude-progress
        powermenu
        monmenu
        ;
    }
    // {
      # JSON in a yuck string
      tailnet-hosts = builtins.toJSON (builtins.toJSON tailnetHosts);
      host-width = toString hostWidth;
    }
    // lib.mapAttrs' (name: px: lib.nameValuePair "${name}-width" (toString px)) dropdownWidth
  );

  palette = lib.concatMapStrings (n: "$" + n + ": ${colors.${n}};\n") base16;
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

  # Claude Code's multiple-choice questions (AskUserQuestion) pop up as a
  # claude-ask card when the user isn't at a terminal: here, or in a work
  # session on the AI master attached to it; see claude-ask-hook.
  claudeAskHook = {
    matcher = "AskUserQuestion";
    hooks = [
      {
        type = "command";
        # profile path, not the store path: stable across rebuilds
        command = "${config.home.profileDirectory}/bin/claude-ask-hook";
        timeout = 960; # claude-ask gives up after 900s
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

  # tells Claude Code sessions about `claude-ask FORM`
  home.file.".claude/skills/ask-card/SKILL.md".source = ./claude-ask-skill.md;

  home = {
    packages = with pkgs; [
      pavucontrol # middle-click volume
      blueman # middle-click bluetooth (fallback for PIN pairing)
      networkmanagerapplet # middle-click network (nm-connection-editor)
      scripts.claude-statusline
      scripts.claude-ask # `claude-ask FORM` for Claude sessions: a card with pictures and inputs
      scripts.claude-ask-hook
      scripts.claude-progress # long-running work as progress bars on the masters' bars
      scripts.brightness # the brightness keys (hyprland.fnl)
      scripts.powermenu # Super+Escape (hyprland.fnl)
      scripts.tailtop # Escape closes it (hyprland.fnl)
      scripts.monmenu # Super+M (hyprland.fnl)
    ];

    activation = {
      claudeStatusline = mergeClaudeSettings {
        filter = ".statusLine = $sl";
        args.sl = claudeStatusLine;
        what = "setting Claude Code's statusLine";
      };

      # Replaces our entry in hooks.PreToolUse (matched by command) and keeps
      # every other hook as it is.
      claudeAskHook = mergeClaudeSettings {
        filter = ''
          (.hooks.PreToolUse // []) as $pre
          | .hooks.PreToolUse = ([$pre[] | select(all(.hooks[]?; .command != $h.hooks[0].command))] + [$h])'';
        args.h = claudeAskHook;
        what = "adding the claude-ask hook";
      };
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
