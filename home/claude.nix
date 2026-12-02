# Claude Code on the personal machines:
# - `claude` launches with the user's system prompt (rendered per working
#   directory, for its memory path) for Sonnet, Opus and Fable. Haiku,
#   subcommands, and runs that bring their own --system-prompt* get the
#   stock behaviour. The prompt is private: the repo has it GPG-encrypted
#   (claude/main.md.gpg), and each host keeps the passphrase, outside the
#   repo, in ~/.config/claude-prompt/passphrase. To edit it:
#     gpg -d home/claude/main.md.gpg > /tmp/main.md   # edit that, then
#     gpg --symmetric --cipher-algo AES256 -o home/claude/main.md.gpg /tmp/main.md
# - `cc-peer-tunnel HOST [PID]` lets sessions here message the Claude Code
#   sessions on another host of this flake, over Tailscale ssh.
# - settings.json gets an allow rule and an auto-mode rule for that, merged
#   in (Claude Code writes the file itself, so it isn't managed).
{
  config,
  lib,
  pkgs,
  hosts,
  ...
}:
let
  template = ./claude/main.md.gpg;

  claude = pkgs.writeShellApplication {
    name = "claude";
    runtimeInputs = [
      pkgs.coreutils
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

      slug=''${PWD//[^A-Za-z0-9]/-}
      mem=$HOME/.claude/projects/$slug/memory/
      out=$HOME/.claude/prompts/rendered/$slug.md
      mkdir -p "$mem" "''${out%/*}"
      # passphrase in $1; prints the prompt
      decrypt() {
        gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 0 \
          --decrypt ${template} <<<"$1" 2>/dev/null
      }
      pass=""
      if [[ -r $passphrase ]]; then pass=$(<"$passphrase"); fi
      if ! prompt=$(decrypt "$pass"); then
        # no saved passphrase, or a wrong one: ask, and save it once it works
        if [[ ! -t 0 || ! -t 2 ]]; then
          echo "claude: no working passphrase in $passphrase and no terminal to ask on; starting without the custom prompt" >&2
          exec "$real" "$@"
        fi
        ok=0
        for _ in 1 2 3; do
          read -rsp "Passphrase for your Claude prompt: " pass </dev/tty
          echo >&2
          if prompt=$(decrypt "$pass"); then
            ok=1
            break
          fi
          echo "That passphrase doesn't decrypt it." >&2
        done
        if (( ! ok )); then
          echo "claude: giving up" >&2
          exit 1
        fi
        mkdir -p "''${passphrase%/*}"
        (umask 077 && printf '%s' "$pass" >"$passphrase")
        echo "Saved to $passphrase." >&2
      fi
      printf '%s\n' "''${prompt//"{{MEMORY_DIR}}"/$mem}" >"$out"
      exec "$real" --system-prompt-file "$out" "$@"
    '';
  };

  # Runs on both ends: prints this host's cc-socks directory, then
  # "PID<TAB>ENTRY" per live native session (its socket is cc-socks/PID.sock;
  # copied entries point at tt-PID.sock and are skipped, so links never chain).
  listSessions = pkgs.writeText "cc-list-sessions" ''
    socks=''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/cc-socks
    echo "$socks"
    for f in ~/.claude/sessions/*.json; do
      [ -e "$f" ] || continue
      pid=''${f##*/}
      pid=''${pid%.json}
      [ -S "$socks/$pid.sock" ] || continue
      printf '%s\t' "$pid"
      tr -d '\n' <"$f"
      echo
    done
  '';

  # cc-peer-tunnel HOST: links every live Claude Code session here with every
  # one on HOST, both ways, so they can message each other. Each link is a
  # transient user unit running one ssh: an import (ssh -L) ends when the
  # remote session does, an export (ssh -R) when the local one does, and
  # either when the connection drops. Stopping a unit removes the copied
  # entry, key and socket; cc-peer-sweep catches what a crash leaves.
  cc-peer-tunnel = pkgs.writeShellApplication {
    name = "cc-peer-tunnel";
    runtimeInputs = [
      pkgs.coreutils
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
      listening() { ss -xlH | grep -qF " $1 "; }

      # Remove a copied entry, its key and socket; never a native session's.
      forget() {
        local pid=$1 entry=$sessions/$1.json
        if [[ -e $entry ]] && [[ $(jq -r '.messagingSocketPath // ""' "$entry" 2>/dev/null) != "$socks/$pid.sock" ]]; then
          rm -f "$entry" "$sessions/$pid".*.key
        fi
        rm -f "$socks/tt-$pid.sock"
      }

      case ''${1:-} in
        _forget)
          check_pid "''${2:-}"
          forget "$2"
          exit 0
          ;;
        _import)
          # _import HOST PID REMOTE_SOCK: until the remote session exits
          check_host "''${2:-}"
          check_pid "''${3:-}"
          printf '%s\n' "$3" | exec ssh "''${ssh_opts[@]}" -L "$socks/tt-$3.sock:$4" "ts.$2" \
            'read -r pid; exec tail --pid="$pid" -f /dev/null'
          ;;
        _export)
          # _export HOST PID REMOTE_SOCK: until the local session exits
          check_host "''${2:-}"
          check_pid "''${3:-}"
          ssh "''${ssh_opts[@]}" -R "$4:$socks/$3.sock" "ts.$2" 'exec tail -f /dev/null' </dev/null &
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
          printf '%s\n' "$3" | ssh "''${ssh_opts[@]}" "ts.$2" 'read -r pid; exec cc-peer-tunnel _forget "$pid"' || true
          exit 0
          ;;
        _sweep)
          # copied entries and tt-* sockets nothing listens on any more
          for entry in "$sessions"/*.json; do
            [[ -e $entry ]] || continue
            pid=''${entry##*/}
            pid=''${pid%.json}
            sock=$(jq -r '.messagingSocketPath // ""' "$entry" 2>/dev/null || true)
            if [[ -n $sock && $sock != "$socks/$pid.sock" ]] && ! listening "$sock"; then
              rm -f "$entry" "$sessions/$pid".*.key
              echo "swept $pid"
            fi
          done
          for sock in "$socks"/tt-*.sock; do
            if [[ -e $sock ]] && ! listening "$sock"; then rm -f "$sock"; fi
          done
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
      here=$(tail -n +2 <<<"$here")
      there=$(tail -n +2 <<<"$there")
      has() { cut -f1 <<<"$2" | grep -qx "$1"; }

      # Their sessions, registered here.
      while IFS=$'\t' read -r pid entry; do
        [[ -n $pid ]] || continue
        name=$(jq -r '.name // "?"' <<<"$entry")
        unit=cc-peer-import-$host-$pid
        if systemctl --user -q is-active "$unit"; then continue; fi
        if has "$pid" "$here"; then
          echo "not importing $name ($pid): a session here has the same PID" >&2
          continue
        fi
        scp -q -o BatchMode=yes "ts.$host:.claude/sessions/$pid.*.key" "$sessions/"
        jq --arg s "$socks/tt-$pid.sock" '.messagingSocketPath = $s' <<<"$entry" >"$sessions/$pid.json.tmp"
        mv "$sessions/$pid.json.tmp" "$sessions/$pid.json"
        systemd-run --user --quiet --collect --unit="$unit" \
          -p ExecStopPost="$me _forget $pid" \
          "$me" _import "$host" "$pid" "$rsocks/$pid.sock"
        echo "$name ($pid) on $host: reachable from here"
      done <<<"$there"

      # Our sessions, registered there.
      while IFS=$'\t' read -r pid entry; do
        [[ -n $pid ]] || continue
        name=$(jq -r '.name // "?"' <<<"$entry")
        unit=cc-peer-export-$host-$pid
        if systemctl --user -q is-active "$unit"; then continue; fi
        if has "$pid" "$there"; then
          echo "not exporting $name ($pid): a session on $host has the same PID" >&2
          continue
        fi
        stage=$(mktemp -d)
        cp "$sessions/$pid".*.key "$stage/"
        jq --arg s "$rsocks/tt-$pid.sock" '.messagingSocketPath = $s' <<<"$entry" >"$stage/$pid.json"
        tar -C "$stage" -c . | ssh -o BatchMode=yes "ts.$host" \
          'umask 077; mkdir -p ~/.claude/sessions && tar -C ~/.claude/sessions -x'
        rm -r "$stage"
        systemd-run --user --quiet --collect --unit="$unit" \
          -p ExecStopPost="$me _unexport $host $pid" \
          "$me" _export "$host" "$pid" "$rsocks/tt-$pid.sock"
        echo "$name ($pid) here: reachable from $host"
      done <<<"$here"
    '';
  };

  # Merged into settings.json: the allow rule, an auto-mode rule saying the
  # same, and the hand-written stopgap rules this replaces, removed.
  allowRules = [
    "Bash(cc-peer-tunnel)"
    "Bash(cc-peer-tunnel *)"
  ];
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
  ];

  systemd.user = {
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
  };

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
      if [[ -f $f && ! -L $f ]]; then
        run mv "$f" "$f.pre-nix"
      fi
    done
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
          .permissions.allow = (((.permissions.allow // []) - $stopgap - $allow) + $allow)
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
