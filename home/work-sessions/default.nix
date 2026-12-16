# Work sessions: a project's terminals, kept in tmux on whichever machine of
# the tailnet the project lives on, and worked in from any of them.
#
#   work               picks a machine (or a session that is running), then a
#                      project: a directory of its ~/work, or a new name.
#                      Super+P opens the picker. See scripts/work.sh.
#   work shift [HOST]  moves the project of the session it runs in to HOST,
#                      Claude Code's conversations included, and carries on
#                      there with `claude --continue`.
#
# A session is a tmux session on the project's machine, one per project. It
# opens in a Ghostty window of its own here, over ssh. Closing the window
# (or losing the connection: sleep, a restart here, an outage) only detaches;
# the terminals keep running there, and the picker lists them as running.
# The window comes back by itself after a dropped connection. A session ends
# when its last terminal closes, or with its machine.
#
# Inside, the keys are Hyprland's, under Alt instead of Super: both are
# generated from ../wm/keys.fnl (tmux.fnl is the tmux side, and lists what
# tmux can't mirror). Super stays Hyprland's, so Super+C closes the window
# and Alt+C the terminal in it. The prefix (Ctrl+A) then an Alt key sends
# that key to the program in the terminal.
#
# The window stands out by colour: each machine has one accent from the
# stylix palette, never the blue of the local focused border. Hyprland draws
# the window's border in it (hyprland.fnl) and tmux its focused terminal's
# border and the machine's badge (tmux.conf).
#
# Ctrl+click on a path opens it on the session's machine (scripts/
# work-open.sh): in a new terminal when a terminal program can show it, else
# in a graphical program that appears on this screen over waypipe (scripts/
# work-display.sh). Those windows close if the connection drops.
#
# Terminals have their machine's own display in the environment, so a
# browser started by an agent opens on the machine the agent runs on.
#
# Every machine is both sides. They should run the same build of this:
# `work` compares and warns when they don't (the "skew" warning), and leaves
# the choice to connect anyway. For the store paths to be comparable,
# nothing the session's machine runs (work-host and what it refers to) may
# differ per host; what does (the accent) is looked up at run time.
{
  config,
  lib,
  pkgs,
  hosts,
  ...
}:
let
  inherit (config.lib.stylix) colors;
  hyprland = config.wayland.windowManager.hyprland.package; # for hyprctl
  fennel = pkgs.luaPackages.fennel;
  wmKeys = import ../wm/keys.nix { inherit pkgs; };

  # --- colours -----------------------------------------------------------------

  # A machine's accent: by its place in flake.nix's list of hosts. base0D is
  # left out (stylix makes it the local focused border), and red comes last
  # (it reads as an error).
  accents = [
    "base0E"
    "base09"
    "base0B"
    "base0A"
    "base0C"
    "base08"
  ];
  accentName =
    host:
    lib.elemAt accents (lib.mod (lib.lists.findFirstIndex (h: h == host) 0 hosts) (lib.length accents));
  # for hosts that aren't in the flake
  defaultAccent = "base0F";

  # "rrggbb" half-way between two palette colours
  mix =
    a: b:
    lib.concatMapStrings
      (
        channel:
        lib.fixedWidthString 2 "0" (
          lib.toLower (
            lib.toHexString (
              (lib.toInt colors."${a}-rgb-${channel}" + lib.toInt colors."${b}-rgb-${channel}") / 2
            )
          )
        )
      )
      [
        "r"
        "g"
        "b"
      ];

  # --- scripts -----------------------------------------------------------------

  script =
    name: runtimeInputs: runtimeEnv:
    pkgs.writeShellApplication {
      inherit name runtimeInputs runtimeEnv;
      text = builtins.readFile (./scripts + "/${name}.sh");
    };

  work-shell = script "work-shell" [ ] {
    WORK_SYSTEMCTL = "${pkgs.systemd}/bin/systemctl";
  };
  work-pane =
    script "work-pane"
      [
        pkgs.coreutils
        pkgs.findutils
        pkgs.fzf
        pkgs.gawk
        pkgs.gnugrep
        pkgs.jq
        pkgs.tmux
      ]
      {
        WORK_SHELL = lib.getExe work-shell;
        WORK_LAYOUT_JQ = "${./layout.jq}";
      };
  work-open =
    script "work-open"
      [
        pkgs.bat
        pkgs.coreutils
        pkgs.file
        pkgs.git
        pkgs.gnused
        pkgs.swayimg
        pkgs.systemd
        pkgs.tmux
        pkgs.util-linux
        pkgs.xdg-utils
        config.programs.zathura.package
      ]
      {
        WORK_SHELL = lib.getExe work-shell;
        WORK_PANE = lib.getExe work-pane;
      };
  work-host =
    script "work-host"
      [
        pkgs.coreutils
        pkgs.findutils
        pkgs.gawk
        pkgs.git
        pkgs.systemd
        pkgs.tmux
        pkgs.waypipe
      ]
      {
        WORK_TMUX_CONF = "${tmuxConf}";
        WORK_ACCENTS = lib.concatMapStringsSep " " (host: "${host}=#${colors.${accentName host}}") hosts;
        WORK_ACCENT_DEFAULT = "#${colors.${defaultAccent}}";
      };
  work-display = script "work-display" [
    pkgs.coreutils
    pkgs.openssh
    pkgs.procps
    pkgs.waypipe
  ] { };
  work =
    script "work"
      [
        hyprland
        pkgs.coreutils
        pkgs.fzf
        pkgs.gnugrep
        pkgs.jq
        pkgs.openssh
        pkgs.rsync
        pkgs.systemd
        pkgs.tailscale
        pkgs.util-linux
        config.programs.ghostty.package
      ]
      {
        WORK_HOST = lib.getExe work-host;
        WORK_BUILD = "${work-host}";
        WORK_GHOSTTY_CONF = "${ghosttyConf}";
      };

  # work-host and work-pane against a real tmux server, in a locale that
  # isn't UTF-8 (scripts/work-sessions-test.sh). Part of the home closure
  # (home.extraDependencies below), so it runs when they change and a
  # failure fails the rebuild.
  roundTrip = pkgs.runCommand "work-sessions-test" {
    nativeBuildInputs = [
      (script "work-sessions-test"
        [
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.tmux
          pkgs.util-linux
        ]
        {
          WORK_HOST = lib.getExe work-host;
          WORK_PANE = lib.getExe work-pane;
        }
      )
    ];
  } "work-sessions-test > $out";

  # --- tmux --------------------------------------------------------------------

  # The server's config: the palette and the scripts as variables, tmux's
  # default menus kept open, tmux.conf, then the key bindings tmux.fnl
  # generates from the shared keys. It is loaded once here, in a throwaway
  # server, so that a mistake in it fails the rebuild rather than the next
  # server start.
  tmuxConf =
    pkgs.runCommand "work-tmux.conf"
      {
        nativeBuildInputs = [
          fennel
          pkgs.tmux
        ];
      }
      ''
        # tmux's own right-click menus, again with -O: they stay open when
        # the button comes up, until a click picks an item or lands
        # elsewhere (without it, letting go anywhere but an item closes the
        # menu). Taken from a throwaway server's bindings; none found means
        # tmux lists them differently now, and fails the build.
        tmux -S "$PWD/defaults.sock" -f /dev/null new-session -d -x 80 -y 24 'sleep 60'
        tmux -S "$PWD/defaults.sock" list-keys > default-keys
        tmux -S "$PWD/defaults.sock" kill-server
        grep -F 'display-menu' default-keys | sed -E 's/display-menu (-O )?/display-menu -O /g' > menus.conf
        if [ "$(grep -c 'display-menu -O' menus.conf)" -lt 5 ]; then
          echo "found too few of tmux's default menus to re-bind" >&2
          exit 1
        fi

        {
          ${lib.concatMapStrings (name: ''
            echo '%hidden ${lib.toUpper name}="#${colors.${name}}"'
          '') (map (n: "base0${n}") (lib.stringToCharacters "0123456789ABCDEF"))}
          echo '%hidden WORK_SHELL="${lib.getExe work-shell}"'
          echo '%hidden WORK_PANE="${lib.getExe work-pane}"'
          echo '%hidden WORK_OPEN="${lib.getExe work-open}"'
          echo '# tmux default menus, with -O (default.nix)'
          cat menus.conf
          cat ${./tmux.conf}
          cp ${wmKeys} wm_keys.lua
          fennel ${./tmux.fnl}
        } > work-tmux.conf

        export WORK_ACCENT='#${colors.${defaultAccent}}'
        tmux -S "$PWD/check.sock" -f /dev/null new-session -d -x 80 -y 24 'sleep 60'
        if ! tmux -S "$PWD/check.sock" source-file work-tmux.conf; then
          echo "work-tmux.conf doesn't load in tmux" >&2
          exit 1
        fi
        tmux -S "$PWD/check.sock" kill-server
        cp work-tmux.conf $out
      '';

  # --- the window --------------------------------------------------------------

  # On top of the everyday Ghostty config, for a session's window:
  # - Ghostty's own Alt+digit (go to tab N) would eat the workspace keys
  # - closing the window detaches, so there is nothing to confirm
  ghosttyConf = pkgs.writeText "work-ghostty.conf" ''
    confirm-close-surface = false
    ${lib.concatMapStrings (n: ''
      keybind = alt+digit_${n}=unbind
      keybind = alt+${n}=unbind
    '') (lib.stringToCharacters "123456789")}
  '';

  # A window attached to HOST has the class work.session.HOST (work.sh makes
  # it, with the same substitution).
  sessionClass = host: "work.session.${lib.replaceStrings [ "." ] [ "_" ] host}";

  # For hyprland.fnl. A window not in focus keeps a muted version of the
  # accent, so it still isn't taken for a local one.
  hyprlandData = pkgs.writeText "work_sessions_data.lua" ''
    return {
      picker = ${builtins.toJSON "${lib.getExe config.programs.ghostty.package} --class=work.picker --title=work --gtk-single-instance=false -e ${lib.getExe work}"},
      sessions = {
        ${lib.concatMapStrings (host: ''
          {
            name = ${builtins.toJSON "work-session-${host}"},
            class = ${builtins.toJSON "^${lib.escapeRegex (sessionClass host)}$"},
            border = ${builtins.toJSON "rgb(${colors.${accentName host}}) rgb(${mix (accentName host) "base00"})"},
          },
        '') hosts}
      },
    }
  '';
  hyprlandConfig =
    pkgs.runCommand "work-sessions.lua"
      {
        nativeBuildInputs = [ fennel ];
      }
      ''
        fennel --compile --correlate ${./hyprland.fnl} > work_sessions.lua
        cp ${hyprlandData} work_sessions_data.lua
        fennel ${../wm/hyprland/check.fnl} work_sessions
        cp work_sessions.lua $out
      '';
in
{
  home.packages = [
    work
    work-host # on PATH: `work` on another machine runs it over ssh
    work-display
  ];

  home.extraDependencies = [ roundTrip ];

  wayland.windowManager.hyprland.extraLuaFiles = {
    work_sessions = hyprlandConfig;
    work_sessions_data = {
      content = hyprlandData;
      autoLoad = false;
    };
  };

  systemd.user.services = {
    # The tmux server. A rebuild must never stop it: that would end every
    # session. sd-switch (home-manager's activation) would, in two cases:
    # - the unit changed. So it names work-host by its place in the profile,
    #   which doesn't change when its store path does, and keep-old says to
    #   leave a running one alone regardless.
    # - the new generation has no such unit (a rollback, a switch to a
    #   config from before work sessions). keep-old isn't read then, but
    #   sd-switch leaves a unit that refuses to be stopped by hand.
    # So `systemctl --user stop work-tmux` is refused too. Shutdown isn't
    # affected. To end the server on purpose, close the sessions, or:
    #   tmux -S $XDG_RUNTIME_DIR/work-sessions/tmux.sock kill-server
    # A new config takes effect when the server next starts.
    work-tmux = {
      Unit = {
        Description = "tmux server holding the work sessions";
        X-SwitchMethod = "keep-old";
        RefuseManualStop = true;
      };
      Service = {
        Type = "forking";
        ExecStart = "${config.home.profileDirectory}/bin/work-host _server";
      };
      Install.WantedBy = [ "default.target" ];
    };

    # The waypipe link to a machine with sessions, started by `work` when it
    # connects there. Restarted for as long as a session window is open
    # (work-display wanted), which brings it back after sleep or an outage.
    "work-display@" = {
      Unit = {
        Description = "Show graphical programs of work sessions on %i here";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session.target" ];
        StartLimitIntervalSec = 0;
      };
      Service = {
        ExecCondition = "${lib.getExe work-display} wanted %i";
        ExecStart = "${lib.getExe work-display} run %i";
        Restart = "always";
        RestartSec = 10;
      };
    };
  };
}
