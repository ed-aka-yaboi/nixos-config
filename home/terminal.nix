{ config, pkgs, lib, ... }:

let
  # TODO: drop once nixpkgs' codex gains these buildInputs on nixos-unstable
  # (already on master). The Rust cargo setup hook now forces system libraries
  # (AWS_LC_SYS_USE_SYSTEM etc.), so aws-lc-sys and friends fail to build
  # without the libraries present for pkg-config.
  codex = pkgs.codex.overrideAttrs (old: {
    buildInputs = old.buildInputs ++ (with pkgs; [ aws-lc oniguruma sqlite zstd ]);
  });
in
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
    codex # overridden above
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
    blesh
  ];

  home.sessionVariables = {
    "SHELL" = "bash";
  };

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
      signing = {
        format = "openpgp";
      };
      settings = {
        user.email = lib.mkIf (config ? email) config.email;
        add.interactive.useBuiltin = false;
        merge.conflictstyle = "diff3";
        diff.tool = "delta";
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
      options = { navigate = true; light = false; };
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

          source ${pkgs.grc}/etc/grc.sh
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

  services.gpg-agent = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    enable = true;
    defaultCacheTtl = 1800;
    enableSshSupport = true;
  };
}
