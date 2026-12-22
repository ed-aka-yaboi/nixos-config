{
  config,
  pkgs,
  lib,
  ...
}:

let
  mergeClaudeSettings = import ./claude/merge-settings.nix { inherit lib pkgs; };
in
{
  imports = [
    ./starship.nix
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
    # database comes prebuilt from the nix-index-database flake input
    nix-index = {
      enable = true;
    };
    nix-index-database.comma.enable = true; # `,` wrapped with that database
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
      tmux.enableShellIntegration = true;
    };
    eza = {
      enable = true;
      icons = "auto";
      git = true;
    };
    bash = {
      enable = true;
      shellAliases = {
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

  # Turn off Claude Code's attribution: empty strings drop the Co-Authored-By
  # trailer from commits and the "Generated with Claude Code" line from PR
  # bodies; sessionUrl = false leaves out the session link. Other attribution
  # keys are left as they are.
  home.activation.claudeAttribution = mergeClaudeSettings {
    args.a = {
      commit = "";
      pr = "";
      sessionUrl = false;
    };
    filter = ".attribution = ((.attribution // {}) + $a)";
    what = "turning off Claude Code's attribution";
  };

  services.gpg-agent = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    enable = true;
    defaultCacheTtl = 1800;
    enableSshSupport = true;
  };
}
