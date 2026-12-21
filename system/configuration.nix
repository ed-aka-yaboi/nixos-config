{
  config,
  lib,
  pkgs,
  ...
}:
let
  # old system generations: garbage collection keeps those younger than
  # keepGenerationsFor, but never fewer than keepGenerations, which is also
  # how many the boot menu lists
  keepGenerations = 5;
  keepGenerationsFor = "7d";
in
{
  imports = [
    ./wm/hyprland
    ./virtualisation.nix
    ./styling
    ./boot-splash
  ];

  nix = {
    package = pkgs.lix;
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      trusted-users = [ "@wheel" ];
      # prebuilt nix-community packages; set here rather than as the flake's
      # nixConfig, which every machine would have to approve by hand
      extra-substituters = [ "https://nix-community.cachix.org" ];
      extra-trusted-public-keys = [
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      ];
      # keep build inputs of live paths, so GC doesn't throw away dev shells' sources
      keep-outputs = true;
      keep-derivations = true;
      # collect garbage during builds once free space drops under 20 GiB, freeing
      # up to 60 GiB, so a burst of builds can't fill the disk (it hit 0 B on
      # 2026-12-09); rooted paths (pins, dev shells) are never collected
      min-free = 20 * 1024 * 1024 * 1024;
      max-free = 60 * 1024 * 1024 * 1024;
    };
    # dedupe identical files in the store via hardlinks
    optimise.automatic = true;
  };

  nixpkgs.config.allowUnfree = true;

  boot = {
    loader = {
      systemd-boot = {
        enable = true;
        configurationLimit = keepGenerations;
        # no editing the kernel command line at the boot menu (init=/bin/sh)
        editor = false;
      };
      efi = {
        canTouchEfiVariables = true;
        efiSysMountPoint = "/boot/efi";
      };
    };
    tmp.useTmpfs = true;

    # Graphical boot: Plymouth (theme in boot-splash/) asks for the LUKS
    # passphrase instead of a prompt among scrolling kernel messages; greetd
    # then autologs in, so it stays one password per boot. Esc shows the text.
    plymouth.enable = true;
    consoleLogLevel = 3;
    kernelParams = [
      "quiet"
      "rd.udev.log_level=3"
      "udev.log_priority=3"
    ]; # plymouth adds "splash"
  };

  networking = {
    networkmanager.enable = true;
    nameservers = [
      "1.1.1.1"
      "8.8.8.8"
    ];
    # ssh, on hosts that run sshd: over Tailscale, and from private addresses,
    # so a machine can be set up over the LAN before Tailscale is logged in.
    # Not from public ones: machines have a public IPv6 address at home. On a
    # laptop, "private" is any network it joins; only keys get in there too.
    firewall = lib.mkIf config.services.openssh.enable {
      interfaces.tailscale0.allowedTCPPorts = [ 22 ];
      extraCommands = ''
        for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16; do
          iptables -A nixos-fw -s "$net" -p tcp --dport 22 -j nixos-fw-accept
        done
        for net in fe80::/10 fc00::/7; do
          ip6tables -A nixos-fw -s "$net" -p tcp --dport 22 -j nixos-fw-accept
        done
      '';
    };
  };

  time.timeZone = "Europe/London";
  i18n.defaultLocale = "en_GB.UTF-8";
  console.keyMap = "us"; # tty

  hardware = {
    graphics.enable = true;
    xpadneo.enable = true; # Xbox controllers over bluetooth
    bluetooth = {
      enable = true;
      # ZMK keyboards pair with Just Works (no display, no passkey entry). BlueZ
      # defaults JustWorksRepairing to "never", so once a bond goes asymmetric --
      # profile cleared on the keyboard but not the host, or vice versa -- the
      # keyboard reconnects unbonded and BlueZ refuses to re-key it instead of
      # prompting. The link then comes up unencrypted and every HID-over-GATT
      # read fails with ATT 0x0E, so the device reads as "connected" with no
      # input. Allow the re-pair so this heals itself.
      settings.General.JustWorksRepairing = "always";
    };
  };

  security.rtkit.enable = true; # realtime scheduling for pipewire

  services = {
    printing.enable = true;
    udisks2.enable = true;
    fstrim.enable = true;
    # Emacs and its daemon unit stay installed, but the daemon isn't started
    # at login for now: Doom's config fails at startup, so the unit only ran
    # into its restart limit on every boot. `systemctl --user start emacs`
    # still starts it by hand; `emacs.enable = true` brings it back at login.
    emacs.install = true;

    # Mesh VPN between the machines, for ssh into the pc from anywhere. Log
    # each host in once with `sudo tailscale up`. openFirewall opens the UDP
    # port for direct (non-relayed) connections.
    tailscale = {
      enable = true;
      openFirewall = true;
    };

    # On hosts that run sshd (hosts/*), only the main user gets in, and only
    # with a key. Not root: that key has no passphrase, so root logins would
    # let anything running as the user skip sudo's password.
    openssh.openFirewall = false; # see networking.firewall above
    openssh.settings = {
      PermitRootLogin = "no";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      # ssh -R to a unix socket replaces a stale one (cc-peer-tunnel)
      StreamLocalBindUnlink = true;
      # drop clients that vanished (a laptop asleep) within ~90s, closing
      # their forwards, instead of after TCP's ~2h
      ClientAliveInterval = 30;
      ClientAliveCountMax = 3;
    };

    pulseaudio.enable = false;
    pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
    };

    # Laptops hibernate at 5%. battery-notify (home/wm/hyprland/eww) reads these
    # numbers and warns once at percentageLow.
    upower = lib.mkIf config.my.hasBattery {
      enable = true;
      percentageLow = 10;
      percentageCritical = 6; # UPower requires action < critical < low
      percentageAction = 5;
      criticalPowerAction = "Hibernate";
    };
  };
  # upowerd is only D-Bus activated, and nothing here asks it anything (the bar
  # reads sysfs), so start it at boot or it would never act on the battery.
  systemd.services.upower = lib.mkIf config.my.hasBattery { wantedBy = [ "multi-user.target" ]; };

  # When the kernel's OOM killer takes a process, systemd by default stops the
  # rest of that process's unit as well. Each terminal window is one unit, so
  # a test binary that ran out of memory took the shell and every job in it
  # along. With "continue" only the process the kernel picked dies.
  systemd.user.settings.Manager.DefaultOOMPolicy = "continue";

  virtualisation.docker = {
    enable = true;
    enableOnBoot = false;
  };

  users.users = {
    ${config.my.user} = {
      isNormalUser = true;
      shell = pkgs.bash;
      description = config.my.user;
      # No initial password: this repo is public. Set one when installing,
      # after nixos-install and before the reboot, or sudo and the lock
      # screen have none to accept:
      #   nixos-enter --root /mnt -c 'passwd <user>'
      extraGroups = [
        "networkmanager"
        "wheel"
        "docker"
        "wireshark"
        "libvirtd"
      ];
      openssh.authorizedKeys.keys = [ (import ./sshPub.nix) ];
      # The user's services run from boot and outlive every login, rather
      # than from first login to last logout: work sessions (home/
      # work-sessions) are a tmux server among them, and mustn't end
      # because a desktop session or the last ssh connection did.
      linger = true;
    };
  };

  environment.systemPackages = with pkgs; [
    pciutils
  ];

  programs = {
    # `nh os switch` (or boot/test): builds with a progress tree and shows what
    # changes before activating. It also does the daily garbage collection
    # (not nix.gc as well: the two conflict, and nix.gc can't keep a minimum).
    nh = {
      enable = true;
      flake = "${config.users.users.${config.my.user}.home}/nixos-config";
      clean = {
        enable = true;
        # daily, with short retention to save disk (it filled on 2026-12-09)
        dates = "daily";
        extraArgs = "--keep ${toString keepGenerations} --keep-since ${keepGenerationsFor}";
      };
    };
    steam.enable = true;
    wireshark = {
      enable = true;
      package = pkgs.wireshark; # the GUI too, not just wireshark-cli
    };
    # run unpatched binaries; these are the libraries they get
    nix-ld = {
      enable = true;
      libraries = with pkgs; [
        alsa-lib
        atk
        at-spi2-atk
        at-spi2-core
        cairo
        cups
        curl
        expat
        fontconfig
        freetype
        fuse3
        gdk-pixbuf
        glib
        gtk3
        icu
        libappindicator-gtk3
        libdrm
        libGL
        libglvnd
        libnotify
        libpulseaudio
        libunwind
        libusb1
        libuuid
        libX11
        libxcb
        libXcomposite
        libXcursor
        libXdamage
        libXext
        libXfixes
        libXi
        libxkbcommon
        libxkbfile
        libxml2
        libXrandr
        libXrender
        libXScrnSaver
        libxshmfence
        libXtst
        mesa
        nspr
        nss
        openssl
        pango
        pipewire
        stdenv.cc.cc
        stdenv.cc.cc.lib
        systemd
        vulkan-loader
        zlib
      ];
    };
  };

  # The release this machine was first installed with: it decides defaults
  # for stateful data (database formats and the like). Don't bump it.
  system.stateVersion = "22.11";
}
