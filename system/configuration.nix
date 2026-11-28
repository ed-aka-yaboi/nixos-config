{ config, lib, pkgs, ... }:
{
  imports =
    [
      ./wm/hyprland
      ./virtualisation.nix
      ./styling
    ];

  nix = {
    package = pkgs.lix;
    settings.trusted-users = [
      "@wheel"
    ];
    extraOptions = ''
      experimental-features = nix-command flakes
      keep-outputs = true
      keep-derivations = true
    '';
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 180d";
    };
    # dedupe identical files in the store via hardlinks
    optimise.automatic = true;
  };

  boot = {
    loader = {
      systemd-boot = {
        enable = true;
        configurationLimit = 5;
      };
      efi = {
        canTouchEfiVariables = true;
        efiSysMountPoint = "/boot/efi";
      };
    };
    kernelPackages = pkgs.linuxPackages_6_12; # linuxPackages_latest is 7.2 which has amdgpu black screen regression
    tmp.useTmpfs = true;

    # Graphical boot: Plymouth (themed by stylix) asks for the LUKS
    # passphrase instead of a prompt among scrolling kernel messages; greetd
    # then autologs in, so it stays one password per boot. Esc shows the text.
    plymouth.enable = true;
    consoleLogLevel = 3;
    kernelParams = [ "quiet" "rd.udev.log_level=3" "udev.log_priority=3" ]; # plymouth adds "splash"
  };

  networking = {
    networkmanager.enable = true;
    nameservers = [ "1.1.1.1" "8.8.8.8" ];
  };


  # Configure network proxy if necessary
  # networking.proxy.default = "http://user:password@proxy:port/";
  # networking.proxy.noProxy = "127.0.0.1,localhost,internal.domain";

  # Set your time zone.
  time.timeZone = "Europe/London";

  i18n.defaultLocale = "en_GB.UTF-8";

  services = {
    dbus.enable = true;
    printing.enable = true;
    udisks2.enable = true;
    fstrim.enable = true;
    udev.enable = true;
    emacs.enable = true;
  };

  virtualisation.docker = {
    enable = true;
    enableOnBoot = false;
  };

  # keymap in tty
  console.keyMap = "us";

  # Enable sound with pipewire.
  hardware = {
    xpadneo.enable = true;
  };
  security.rtkit.enable = true;
  services = {
    pulseaudio.enable = false;
    pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
      # If you want to use JACK applications, uncomment this
      #jack.enable = true;

      # use the example session manager (no others are packaged yet so this is enabled by default,
      # no need to redefine it in your config for now)
      #media-session.enable = true;
    };
  };

  # Define a user account. Don't forget to set a password with ‘passwd’ after flashing.
  users.users = {
    "${config.user}" = {
      isNormalUser = true;
      shell = pkgs.bash;
      description = "${config.user}";
      initialPassword = "a";
      extraGroups = [ "networkmanager" "wheel" "docker" "wireshark" "libvirtd" ];
      openssh.authorizedKeys.keys = [
        (import ./sshPub.nix)
      ];
    };
    root.openssh.authorizedKeys.keys = [
      (import ./sshPub.nix)
    ];
  };

  # Allow unfree packages
  nixpkgs.config.allowUnfree = true;

  # List packages installed in system profile. To search, run:
  # $ nix search wget
  environment.systemPackages = with pkgs; [
    pciutils
  ];

  programs = {
    # running binaries on nix
    nix-ld.enable = true;
    steam.enable = true;
    wireshark = {
      enable = true;
      package = pkgs.wireshark; # the GUI too, not just wireshark-cli
    };
  };

  programs.nix-ld.libraries = with pkgs; [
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

  hardware = {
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
    graphics.enable = true;
  };

  # Laptops hibernate at 5%. battery-notify (home/wm/hyprland/eww) reads these
  # numbers and warns once at percentageLow.
  services.upower = lib.mkIf config.hasBattery {
    enable = true;
    percentageLow = 10;
    percentageCritical = 6; # UPower requires action < critical < low
    percentageAction = 5;
    criticalPowerAction = "Hibernate";
  };
  # upowerd is only D-Bus activated, and nothing here asks it anything (the bar
  # reads sysfs), so start it at boot or it would never act on the battery.
  systemd.services.upower = lib.mkIf config.hasBattery { wantedBy = [ "multi-user.target" ]; };

  # Some programs need SUID wrappers, can be configured further or are
  # started in user sessions.
  # programs.mtr.enable = true;
  # programs.gnupg.agent = {
  #   enable = true;
  #   enableSSHSupport = true;
  # };

  # List services that you want to enable:

  # Enable the OpenSSH daemon.
  # services.openssh.enable = true;

  # Open ports in the firewall.
  # networking.firewall.allowedTCPPorts = [ ... ];
  # networking.firewall.allowedUDPPorts = [ ... ];
  # Or disable the firewall altogether.
  # networking.firewall.enable = false;

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It‘s perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "22.11"; # Did you read the comment?

}
