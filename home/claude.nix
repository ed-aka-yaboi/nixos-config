# Claude Code on the personal machines:
# - `claude` launches with the user's system prompt (rendered per working
#   directory, for its memory path) for Sonnet, Opus and Fable. Haiku,
#   subcommands, and runs that bring their own --system-prompt* get the
#   stock behaviour. The prompt is private: the repo has it GPG-encrypted
#   (claude/main.md.gpg), and each host keeps the passphrase, outside the
#   repo, in ~/.config/claude-prompt/passphrase. Edit it with
#   `claude-prompt-edit` in the repo.
# - `cc-peer-tunnel HOST` lets sessions here and on another host of this
#   flake message each other, over Tailscale ssh. A timer reruns it every
#   minute, so links come back after sleep, travel or a dropped connection,
#   and new sessions get linked.
# - settings.json gets an allow rule and an auto-mode rule for that, merged
#   in (Claude Code writes the file itself, so it isn't managed).
{
  config,
  lib,
  pkgs,
  hosts,
  osConfig,
  ...
}:
let
  # Each pair of hosts is linked by one side only, or two timers could make
  # the same link at once: the host earlier in flake.nix's list (the laptop)
  # links to the ones after it. It is the one that sleeps and moves, so it
  # notices first when the link can come back.
  linkTo = lib.drop (
    1 + lib.lists.findFirstIndex (h: h == osConfig.networking.hostName) (lib.length hosts) hosts
  ) hosts;
  template = ./claude/main.md.gpg;

  claude = pkgs.writeShellApplication {
    name = "claude";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.gnupg
      pkgs.jq
    ];
    text = ''
      real=${lib.getExe pkgs.claude-code}
      passphrase=$HOME/.config/claude-prompt/passphrase

      model=''${ANTHROPIC_MODEL:-}
      own_prompt=0
      prev=""
      for a in "$@"; do
        if [[ $prev == --model ]]; then model=$a; fi
        case $a in
          --model=*) model=''${a#--model=} ;;
          --system-prompt | --system-prompt=* | --system-prompt-file | --system-prompt-file=*) own_prompt=1 ;;
        esac
        prev=$a
      done
      if [[ -z $model ]]; then
        model=$(jq -r '.model // ""' "$HOME/.claude/settings.json" 2>/dev/null || true)
      fi

      case ''${1:-} in
        agent | agents | attach | auth | auto-mode | computer | conversation | doctor | findings | fix | gateway | import | install | kill | latest | logs | mcp | plugin | plugins | purge | respawn | review | rm | sessions | setup-token | stop | terminal | ultrareview | update | upgrade | worktree | --version | -v | --help | -h)
          exec "$real" "$@"
          ;;
      esac
      if [[ $model == *haiku* || $own_prompt == 1 ]]; then
        exec "$real" "$@"
      fi

      # Claude Code keys a project's memory on its git repository (the main
      # one, for a worktree), not on the directory it was started in.
      project=$PWD
      if common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
        && [[ $common == */.git ]]; then
        project=''${common%/.git}
      fi
      slug=''${project//[^A-Za-z0-9]/-}
      mem=$HOME/.claude/projects/$slug/memory/
      out=$HOME/.claude/prompts/rendered/$slug.md
      mkdir -p "$mem" "''${out%/*}"

      # passphrase in $1; prints the prompt, gpg's complaints go to $errors
      errors=$(mktemp)
      stock() {
        rm -f -- "''${errors:?}"
        exec "$real" "$@"
      }
      decrypt() {
        gpg --batch --quiet --no-symkey-cache --pinentry-mode loopback \
          --passphrase-fd 0 --decrypt ${template} <<<"$1" 2>"$errors"
      }
      pass=""
      if [[ -r $passphrase ]]; then pass=$(<"$passphrase"); fi
      if ! prompt=$(decrypt "$pass"); then
        # no saved passphrase, or a wrong one: ask, and save it once it works
        if [[ ! -t 0 || ! -t 2 ]]; then
          echo "claude: no working passphrase in $passphrase and no terminal to ask on; starting without the custom prompt" >&2
          stock "$@"
        fi
        ok=0
        for _ in 1 2 3; do
          IFS= read -rsp "Passphrase for your Claude prompt (Enter to start without it): " pass </dev/tty
          echo >&2
          if [[ -z $pass ]]; then
            stock "$@"
          fi
          if prompt=$(decrypt "$pass"); then
            ok=1
            break
          fi
          echo "That didn't decrypt it: $(<"$errors")" >&2
        done
        if (( ! ok )); then
          echo "claude: giving up" >&2
          rm -f -- "''${errors:?}"
          exit 1
        fi
        mkdir -p "''${passphrase%/*}"
        (umask 077 && printf '%s' "$pass" >"$passphrase")
        echo "Saved to $passphrase." >&2
      fi
      # written whole, then renamed: another launch may be reading it
      printf '%s\n' "''${prompt//"{{MEMORY_DIR}}"/$mem}" >"$out.$$"
      mv "$out.$$" "$out"
      rm -f -- "''${errors:?}"
      exec "$real" --system-prompt-file "$out" "$@"
    '';
  };

  # Runs on both ends. Prints this host's cc-socks directory; then, per live
  # native session, "PID<TAB>ENTRY" (native: its entry points at
  # cc-socks/PID.sock and that socket exists; copies point at tt-PID.sock,
  # so links never chain); then "UNIT<TAB>NAME" per active cc-peer link unit.
  listSessions = pkgs.writeText "cc-list-sessions" ''
    socks=''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/cc-socks
    echo "$socks"
    for f in ~/.claude/sessions/*.json; do
      [ -e "$f" ] || continue
      pid=''${f##*/}
      pid=''${pid%.json}
      [ -S "$socks/$pid.sock" ] || continue
      grep -Eq "\"messagingSocketPath\": *\"$socks/$pid\.sock\"" "$f" || continue
      printf '%s\t' "$pid"
      tr -d '\n' <"$f"
      echo
    done
    systemctl --user list-units --state=active --plain --no-legend 'cc-peer-*' 2>/dev/null \
      | while read -r unit _; do printf 'UNIT\t%s\n' "''${unit%.service}"; done
  '';

  # cc-peer-tunnel HOST: links every live Claude Code session here with every
  # one on HOST, both ways, so they can message each other and reply. Each
  # link is a transient user unit running one ssh, made by whichever host
  # ran the command (the other host's units are checked, so running it on
  # both never doubles a link):
  # - import (ssh -L): their session, registered here; ends with that
  #   session (a remote `tail --pid`) or the connection.
  # - export (ssh -R): our session, registered there; ends with our session
  #   or the connection.
  # Stopping a unit removes the copied entry, key and socket it made; the
  # cc-peer-sweep timer removes what crashes and reboots leave.
  cc-peer-tunnel = pkgs.writeShellApplication {
    name = "cc-peer-tunnel";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
      pkgs.gnutar
      pkgs.iproute2
      pkgs.jq
      pkgs.openssh
      pkgs.systemd
    ];
    text = ''
      hosts=(${lib.escapeShellArgs hosts})
      self=$(uname -n)
      me=$(readlink -f "$0")
      sessions=$HOME/.claude/sessions
      socks=''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/cc-socks
      ssh_opts=(-o BatchMode=yes -o ConnectTimeout=10 -o ExitOnForwardFailure=yes
        -o StreamLocalBindUnlink=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3)
      umask 077

      usage() {
        echo "usage: cc-peer-tunnel HOST   (one of: ''${hosts[*]}, not this one)" >&2
        exit 2
      }
      check_host() {
        local h
        for h in "''${hosts[@]}"; do
          if [[ $1 == "$h" && $1 != "$self" ]]; then return 0; fi
        done
        usage
      }
      check_pid() { [[ $1 =~ ^[0-9]+$ ]] || usage; }
      # a cc-socks path: $2 is the file name pattern
      check_sock() { [[ $1 =~ ^/run/user/[0-9]+/cc-socks/$2$ ]] || usage; }
      listening() {
        local all
        all=$(ss -xlH)
        grep -qF " $1 " <<<"$all"
      }
      # a copy made by these links: its entry points at tt-PID.sock
      is_copy() {
        local sock
        sock=$(jq -r '.messagingSocketPath // ""' "$1" 2>/dev/null) || return 1
        [[ $sock == "$socks/tt-$2.sock" ]]
      }
      # the copied entry, key and socket for PID (already checked numeric)
      remove_copy() {
        rm -f -- "''${sessions:?}/$1.json" "''${sessions:?}/$1".*.key
      }
      remove_sock() {
        rm -f -- "''${socks:?}/tt-$1.sock"
      }

      case ''${1:-} in
        _forget)
          check_pid "''${2:-}"
          if is_copy "$sessions/$2.json" "$2"; then remove_copy "$2"; fi
          remove_sock "$2"
          exit 0
          ;;
        _import)
          # _import HOST PID REMOTE_SOCK: until the remote session exits
          check_host "''${2:-}"
          check_pid "''${3:-}"
          check_sock "''${4:-}" "$3\.sock"
          printf '%s\n' "$3" | exec ssh "''${ssh_opts[@]}" -L "$socks/tt-$3.sock:$4" "ts.$2" \
            'read -r pid; exec tail --pid="$pid" -f /dev/null'
          ;;
        _export)
          # _export HOST PID REMOTE_SOCK: until the local session exits
          check_host "''${2:-}"
          check_pid "''${3:-}"
          check_sock "''${4:-}" "tt-$3\.sock"
          ssh "''${ssh_opts[@]}" -N -R "$4:$socks/$3.sock" "ts.$2" </dev/null &
          tunnel=$!
          tail --pid="$3" -f /dev/null &
          session=$!
          wait -n || true
          kill "$tunnel" "$session" 2>/dev/null || true
          exit 0
          ;;
        _unexport)
          check_host "''${2:-}"
          check_pid "''${3:-}"
          printf '%s\n' "$3" | ssh -o BatchMode=yes -o ConnectTimeout=10 "ts.$2" \
            'read -r pid; exec cc-peer-tunnel _forget "$pid"' || true
          exit 0
          ;;
        _sweep)
          # copies (and tt-* sockets) nothing listens on any more; anything
          # younger than 2 minutes may be a link still coming up
          while IFS= read -r -d "" entry; do
            pid=''${entry##*/}
            pid=''${pid%.json}
            [[ $pid =~ ^[0-9]+$ ]] || continue
            if is_copy "$entry" "$pid" && ! listening "$socks/tt-$pid.sock"; then
              remove_copy "$pid"
              echo "swept $pid"
            fi
          done < <(find "$sessions" -maxdepth 1 -name '*.json' -mmin +2 -print0 2>/dev/null)
          while IFS= read -r -d "" sock; do
            pid=''${sock##*/tt-}
            pid=''${pid%.sock}
            [[ $pid =~ ^[0-9]+$ ]] || continue
            if ! listening "$sock"; then remove_sock "$pid"; fi
          done < <(find "$socks" -maxdepth 1 -name 'tt-*.sock' -mmin +2 -print0 2>/dev/null)
          exit 0
          ;;
      esac

      (( $# == 1 )) || usage
      host=''${1#ts.}
      check_host "$host"
      mkdir -p "$sessions" "$socks"

      here=$("$BASH" ${listSessions})
      there=$(ssh -o BatchMode=yes -o ConnectTimeout=10 "ts.$host" bash -s <${listSessions})
      rsocks=$(head -n1 <<<"$there")
      check_sock "$rsocks/1.sock" "1\.sock"
      here_units=$(grep '^UNIT' <<<"$here" | cut -f2 || true)
      there_units=$(grep '^UNIT' <<<"$there" | cut -f2 || true)
      here=$(tail -n +2 <<<"$here" | grep -v '^UNIT' || true)
      there=$(tail -n +2 <<<"$there" | grep -v '^UNIT' || true)
      has() { cut -f1 <<<"$2" | grep -qx "$1"; }
      wait_listening() {
        local _
        for _ in $(seq 20); do
          if listening "$1"; then return 0; fi
          sleep 0.5
        done
        return 1
      }

      # their session PID, registered here
      import_one() {
        local pid=$1 entry=$2 name unit
        name=$(jq -r '.name // "?"' <<<"$entry")
        unit=cc-peer-import-$host-$pid
        # already linked, from here or (as their export) from there
        if grep -qx "$unit" <<<"$here_units" || grep -qx "cc-peer-export-$self-$pid" <<<"$there_units"; then
          return 0
        fi
        if has "$pid" "$here"; then
          echo "not linking $name ($pid) on $host: a session here has the same PID" >&2
          return 0
        fi
        scp -q -o BatchMode=yes "ts.$host:.claude/sessions/$pid.*.key" "$sessions/" || return 1
        jq --arg s "$socks/tt-$pid.sock" '.messagingSocketPath = $s' <<<"$entry" >"$sessions/$pid.json.tmp" || return 1
        mv "$sessions/$pid.json.tmp" "$sessions/$pid.json"
        systemd-run --user --quiet --collect --unit="$unit" \
          -p ExecStopPost="$me _forget $pid" \
          "$me" _import "$host" "$pid" "$rsocks/$pid.sock" || return 1
        if wait_listening "$socks/tt-$pid.sock"; then
          echo "$name ($pid) on $host: reachable from here"
        else
          echo "$name ($pid) on $host: the tunnel didn't come up; see journalctl --user -u $unit" >&2
          return 1
        fi
      }

      # our session PID, registered there
      export_one() {
        local pid=$1 entry=$2 name unit stage ok=0
        name=$(jq -r '.name // "?"' <<<"$entry")
        unit=cc-peer-export-$host-$pid
        if grep -qx "$unit" <<<"$here_units" || grep -qx "cc-peer-import-$self-$pid" <<<"$there_units"; then
          return 0
        fi
        if has "$pid" "$there"; then
          echo "not linking $name ($pid): a session on $host has the same PID" >&2
          return 0
        fi
        stage=$(mktemp -d)
        if cp "$sessions/$pid".*.key "$stage/" \
          && jq --arg s "$rsocks/tt-$pid.sock" '.messagingSocketPath = $s' <<<"$entry" >"$stage/$pid.json" \
          && tar -C "$stage" -c . | ssh -o BatchMode=yes -o ConnectTimeout=10 "ts.$host" \
            'umask 077; mkdir -p ~/.claude/sessions "''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/cc-socks" && tar -C ~/.claude/sessions -x'; then
          ok=1
        fi
        rm -rf -- "''${stage:?}"
        (( ok )) || return 1
        systemd-run --user --quiet --collect --unit="$unit" \
          -p ExecStopPost="$me _unexport $host $pid" \
          "$me" _export "$host" "$pid" "$rsocks/tt-$pid.sock" || return 1
        sleep 2
        if systemctl --user -q is-active "$unit"; then
          echo "$name ($pid) here: reachable from $host"
        else
          echo "$name ($pid) here: the tunnel didn't come up; see journalctl --user -u $unit" >&2
          return 1
        fi
      }

      failed=0
      while IFS=$'\t' read -r pid entry; do
        [[ -n $pid ]] || continue
        import_one "$pid" "$entry" || failed=1
      done <<<"$there"
      while IFS=$'\t' read -r pid entry; do
        [[ -n $pid ]] || continue
        export_one "$pid" "$entry" || failed=1
      done <<<"$here"
      exit "$failed"
    '';
  };

  # `claude-prompt-edit`, in the repo: decrypts home/claude/main.md.gpg into
  # a private file, opens $EDITOR, and encrypts it back with the saved
  # passphrase (so a typo can't change it).
  claude-prompt-edit = pkgs.writeShellApplication {
    name = "claude-prompt-edit";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diffutils
      pkgs.git
      pkgs.gnupg
    ];
    text = ''
      passphrase=$HOME/.config/claude-prompt/passphrase
      root=$(git rev-parse --show-toplevel)
      enc=$root/home/claude/main.md.gpg
      if [[ ! -f $enc ]]; then
        echo "run this inside nixos-config" >&2
        exit 1
      fi
      if [[ ! -r $passphrase ]]; then
        echo "no $passphrase; start claude once to save it" >&2
        exit 1
      fi
      umask 077
      work=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/claude-prompt.XXXXXX")
      trap 'rm -rf -- "''${work:?}"' EXIT
      crypt() {
        gpg --batch --quiet --no-symkey-cache --pinentry-mode loopback \
          --passphrase-file "$passphrase" "$@"
      }
      crypt --decrypt "$enc" >"$work/main.md"
      cp "$work/main.md" "$work/before"
      "''${EDITOR:-vi}" "$work/main.md"
      if cmp -s "$work/main.md" "$work/before"; then
        echo "unchanged"
        exit 0
      fi
      crypt --symmetric --cipher-algo AES256 -o "$work/main.md.gpg" "$work/main.md"
      mv "$work/main.md.gpg" "$enc"
      echo "re-encrypted $enc"
    '';
  };

  # Merged into settings.json: the allow rule, an auto-mode rule saying the
  # same, and the hand-written stopgap rules this replaces, removed.
  allowRules = lib.concatMap (h: [
    "Bash(cc-peer-tunnel ${h})"
    "Bash(cc-peer-tunnel ts.${h})"
  ]) hosts;
  autoModeRule = "Running cc-peer-tunnel, and the SSH tunnels it opens between ${
    lib.concatMapStringsSep " and " (h: "ts.${h}") hosts
  } for Claude Code peer messaging (including copying a session's ~/.claude/sessions/<pid>.json entry and key between them), is approved by the user. Only these hosts on the user's tailnet are covered.";
  stopgapRules = lib.concatMap (h: [
    "Bash(ssh -fN -o ExitOnForwardFailure=yes -L /run/user/1000/cc-socks/tt-*.sock:/run/user/1000/cc-socks/*.sock ts.${h})"
    "Bash(scp -q \"ts.${h}:.claude/sessions/*\" /home/sigkill/.claude/sessions/)"
  ]) hosts;
in
{
  home.packages = [
    (lib.hiPrio claude) # over claude-code's own bin/claude
    cc-peer-tunnel
    claude-prompt-edit
  ];

  systemd.user = lib.mkMerge (
    map (peer: {
      services."cc-peer-link-${peer}" = {
        Unit.Description = "Link Claude Code sessions with ${peer}";
        Service = {
          Type = "oneshot";
          # "-": a peer that is asleep or offline isn't a failed unit
          ExecStart = "-${lib.getExe cc-peer-tunnel} ${peer}";
        };
      };
      timers."cc-peer-link-${peer}" = {
        Unit.Description = "Relink Claude Code sessions with ${peer} every minute";
        Timer = {
          OnStartupSec = "30s";
          OnUnitActiveSec = "1min";
          AccuracySec = "10s";
        };
        Install.WantedBy = [ "timers.target" ];
      };
    }) linkTo
    ++ [
      {
        services.cc-peer-sweep = {
          Unit.Description = "Remove Claude Code peer links whose session or tunnel is gone";
          Service = {
            Type = "oneshot";
            ExecStart = "${lib.getExe cc-peer-tunnel} _sweep";
          };
        };
        timers.cc-peer-sweep = {
          Unit.Description = "Sweep stale Claude Code peer links";
          Timer = {
            OnStartupSec = "1min";
            OnUnitActiveSec = "5min";
          };
          Install.WantedBy = [ "timers.target" ];
        };
      }
    ]
  );

  # The hand-made launcher this replaces: a symlink in ~/.npm-global/bin,
  # which comes first on PATH, would shadow the wrapper. Old files are kept
  # as *.pre-nix.
  home.activation.claudeRetireOldLauncher = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    old=$HOME/.claude/prompts/claude-launch
    link=${config.home.homeDirectory}/.npm-global/bin/claude
    if [[ -L $link && $(readlink "$link") == "$old" ]]; then
      run rm "$link"
    fi
    for f in "$old" "$HOME/.claude/prompts/main.md"; do
      if [[ -f $f && ! -L $f && ! -e $f.pre-nix ]]; then
        run mv "$f" "$f.pre-nix"
      fi
    done
  '';

  # Keep session transcripts. Claude Code deletes them after 30 days by default, and they are the
  # raw traces Tender's usage evidence is built from.
  home.activation.claudeKeepTranscripts = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    settings="$HOME/.claude/settings.json"
    jq() { ${lib.getExe pkgs.jq} "$@"; }
    run mkdir -p "$HOME/.claude"
    if [[ ! -e $settings ]]; then
      run sh -c 'echo "{}" > "$1"' _ "$settings"
    fi
    if merged=$(jq '.cleanupPeriodDays = 36500' "$settings" 2>/dev/null); then
      if ! jq -e --argjson merged "$merged" '. == $merged' "$settings" >/dev/null; then
        tmp=$(mktemp "$settings.XXXXXX")
        printf '%s\n' "$merged" >"$tmp"
        chmod --reference="$settings" "$tmp"
        run mv "$tmp" "$settings"
        rm -f "$tmp" # only still there in dry-run mode
      fi
    else
      warnEcho "$settings isn't valid JSON; not setting cleanupPeriodDays"
    fi
  '';

  home.activation.claudePeerTunnel = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    settings="$HOME/.claude/settings.json"
    jq() { ${lib.getExe pkgs.jq} "$@"; }
    run mkdir -p "$HOME/.claude"
    if [[ ! -e $settings ]]; then
      run sh -c 'echo "{}" > "$1"' _ "$settings"
    fi
    if merged=$(jq \
        --argjson allow ${lib.escapeShellArg (builtins.toJSON allowRules)} \
        --argjson stopgap ${lib.escapeShellArg (builtins.toJSON stopgapRules)} \
        --arg rule ${lib.escapeShellArg autoModeRule} '
          .permissions.allow = (
              [(.permissions.allow // [])[] | select(startswith("Bash(cc-peer-tunnel") | not)]
              - $stopgap + $allow)
          | .autoMode.allow = (
              (.autoMode.allow // ["$defaults"])
              | map(select(startswith("Running cc-peer-tunnel") | not))
              | if index("$defaults") == null then ["$defaults"] + . else . end
              | . + [$rule])' \
        "$settings" 2>/dev/null); then
      if ! jq -e --argjson merged "$merged" '. == $merged' "$settings" >/dev/null; then
        tmp=$(mktemp "$settings.XXXXXX")
        printf '%s\n' "$merged" >"$tmp"
        chmod --reference="$settings" "$tmp"
        run mv "$tmp" "$settings"
        rm -f "$tmp" # only still there in dry-run mode
      fi
    else
      warnEcho "$settings isn't valid JSON; not adding the cc-peer-tunnel rules"
    fi
  '';
}
