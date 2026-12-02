{
  config,
  pkgs,
  lib,
  ...
}:

{
  imports = [
    ./starship_settings.nix
    ./ghostty.nix
    ./editor
    ./languages
  ];

  home.packages = with pkgs; [
    bat
    claude-code
    codex
    dig
    dust
    fd
    file
    grc
    htop-vim
    inetutils
    jq
    libiconvReal
    mutt
    parallel
    pup
    python3
    qemu
    ripgrep
    sd
    termshark
    tldr
    tree
    unzip
    uv
    wget
    zip
  ];

  programs = {
    zathura = {
      enable = true;
      options = {
        "zoom-step" = 20;
        "scroll-step" = 80;

        "selection-clipboard" = "clipboard";
        "incremental-search" = "true";
      };
    };
    command-not-found.enable = false;
    # database comes prebuilt from the nix-index-database flake input
    nix-index = {
      enable = true;
      enableBashIntegration = true;
    };
    nix-index-database.comma.enable = true; # `,` wrapped with that database
    starship = {
      enable = true;
    };
    git = {
      enable = true;
      lfs.enable = true;
      settings = {
        user.email = lib.mkIf (config.my.email != null) config.my.email;
        merge.conflictstyle = "zdiff3";
        diff.colorMoved = "default";
        init.defaultBranch = "master";
        alias = {
          s = "status";
          d = "diff";
        };
      };
    };
    delta = {
      enable = true;
      enableGitIntegration = true;
      options = {
        navigate = true;
        light = false;
      };
    };
    gpg = {
      enable = true;
    };
    direnv = {
      enable = true;
      nix-direnv.enable = true;
    };
    fzf = {
      enable = true;
      enableBashIntegration = true;
      tmux.enableShellIntegration = true;
    };
    eza = {
      enable = true;
      enableBashIntegration = true;
      icons = "auto";
      git = true;
    };
    bash = {
      enable = true;
      shellAliases = {
        bm = "bashmount";
        mv = "mv -i";
        lg = "lazygit";
        e = "$EDITOR";
      };
      # ble.sh's documented setup: load it first without attaching, let the
      # other integrations (fzf, direnv, starship, zoxide) hook in, then
      # attach last (the ble-attach below).
      bashrcExtra = ''
        if [[ $- == *i* ]]; then
          source ${pkgs.blesh}/share/blesh/ble.sh --noattach
          bleopt prompt_ruler=
        fi
      '';
      initExtra = lib.mkMerge [
        ''
          _greetings=("(⚈∇⚈ )" "(✿╹◡╹)" "/ᐠ. ᴗ.ᐟ\\" "/ᐠ.ꞈ.ᐟ\\" "/ᐠ_ ꞈ _ᐟ\\")
          echo "''${_greetings[$RANDOM % ''${#_greetings[@]}]}"
          unset _greetings

          # grc colourises df, diff, ip, make... via aliases, which its script
          # only defines when GRC_ALIASES=true.
          GRC_ALIASES=true source ${pkgs.grc}/etc/profile.d/grc.sh
        ''
        (lib.mkOrder 5000 ''
          [[ ! ''${BLE_VERSION-} ]] || ble-attach
        '')
      ];
    };
    zoxide.enable = true;
    broot = {
      enable = true;
    };
    lazygit.enable = true;
    tmux = {
      enable = true;
      clock24 = true;
      shortcut = "a";
      terminal = "screen-256color";
      escapeTime = 0;
      baseIndex = 1;
      sensibleOnTop = true;
      tmuxinator.enable = true;
      plugins = with pkgs.tmuxPlugins; [
        yank
        prefix-highlight
        better-mouse-mode
        extrakto
        pain-control
      ];
    };
  };

  # Claude Code owns ~/.claude/settings.json (it writes /model, /effort, ...
  # there), so merge the attribution keys in rather than managing the file.
  # Empty strings drop the Co-Authored-By trailer from commits and the
  # "Generated with Claude Code" line from PR bodies; sessionUrl = false
  # leaves out the session link. Other attribution keys are left as they are.
  home.activation.claudeAttribution = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    settings="$HOME/.claude/settings.json"
    attribution=${
      lib.escapeShellArg (
        builtins.toJSON {
          commit = "";
          pr = "";
          sessionUrl = false;
        }
      )
    }
    jq() { ${lib.getExe pkgs.jq} "$@"; }
    run mkdir -p "$HOME/.claude"
    if [[ ! -e $settings ]]; then
      run sh -c 'echo "{}" > "$1"' _ "$settings"
    fi
    if merged=$(jq --argjson a "$attribution" '.attribution = ((.attribution // {}) + $a)' \
        "$settings" 2>/dev/null); then
      if ! jq -e --argjson merged "$merged" '. == $merged' "$settings" >/dev/null; then
        tmp=$(mktemp "$settings.XXXXXX")
        printf '%s\n' "$merged" >"$tmp"
        chmod --reference="$settings" "$tmp"
        run mv "$tmp" "$settings"
        rm -f "$tmp" # only still there in dry-run mode
      fi
    else
      warnEcho "$settings isn't valid JSON; not turning off Claude Code's attribution"
    fi
  '';

  services.gpg-agent = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    enable = true;
    defaultCacheTtl = 1800;
    enableSshSupport = true;
  };
}
