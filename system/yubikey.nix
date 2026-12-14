# The YubiKey, on every host.
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  # Every LUKS volume in the disko layout (diskoTemplate.nix): crypted (root)
  # and cryptswap. A disk without a partition table has none.
  volumes = lib.concatMap (
    disk:
    lib.mapAttrsToList
      (_: part: {
        inherit (part.content) name;
        inherit (part) device;
      })
      (lib.filterAttrs (_: part: (part.content.type or null) == "luks") (disk.content.partitions or { }))
  ) (lib.attrValues config.disko.devices.disk);

  # `enroll-yubikey` puts the YubiKey in those volumes' LUKS headers (see
  # enroll-yubikey.sh). A new machine runs it from the installer, before
  # nixos-install: `nix run .#enroll-yubikey-<host>` (flake.nix).
  enroll-yubikey = pkgs.writeShellApplication {
    name = "enroll-yubikey";
    runtimeInputs = with pkgs; [
      coreutils
      cryptsetup
      gnugrep
      jq
      systemd
      util-linux
    ];
    text = ''
      ENROLL_HOST=${lib.escapeShellArg config.networking.hostName}
      ENROLL_VOLUME_NAMES=(${lib.escapeShellArgs (map (v: v.name) volumes)})
      ENROLL_VOLUME_DEVICES=(${lib.escapeShellArgs (map (v: v.device) volumes)})
    ''
    + builtins.readFile ./enroll-yubikey.sh;
  };

  # The unlock units, as systemd's crypttab generator names them.
  units = map (v: "systemd-cryptsetup@${utils.escapeSystemdPath v.name}.service") volumes;
in
{
  # Smart-card daemon: anything using the YubiKey's PIV (CCID) interface
  # needs it, such as keys wrapped to PIV on the thinkpad. FIDO2 unlock at
  # boot doesn't.
  services.pcscd.enable = true;

  boot.initrd = {
    # The YubiKey's FIDO2 interface unlocks every LUKS volume at boot: plug it
    # in and touch it, no typing, so a Bluetooth keyboard works from greetd on.
    # Without it, or on a volume it isn't enrolled in, Plymouth falls back to
    # the passphrase after token-timeout. The enrollment lives in the LUKS
    # header, put there by enroll-yubikey; nothing secret here.
    #
    # systemd-cryptsetup counts the YubiKey as one of its tries, so tries=4
    # leaves three for the passphrase. systemd caches the passphrase across
    # volumes, so a typo in the first entry spends a try on each of them.
    luks.devices = lib.listToAttrs (
      map (v: {
        inherit (v) name;
        value.crypttabExtraOpts = [
          "fido2-device=auto"
          "token-timeout=5"
          "tries=4"
        ];
      }) volumes
    );

    # A failed unlock fails its unit: after the last wrong passphrase, or when
    # the YubiKey is plugged in but not touched in time (systemd treats that
    # timeout as fatal rather than falling back). For crypted that is
    # emergency mode, a text screen and Enter; for cryptswap the boot goes on
    # without swap and a hibernated session is lost, its image left to be
    # resumed stale later. So restart the unit instead: it flashes the key
    # again, or with the key pulled out the graphical passphrase prompt
    # follows. RestartMode=direct keeps the unit from passing through
    # "failed", which would fail its start job and set all that off anyway.
    # A header that fails at once still stops, at systemd's default start
    # limit of 5 starts in 10 s. (Checked once in NixOS VM tests with an
    # emulated key, 2026-12-13; the tests aren't kept in this repo.)
    systemd.services = lib.genAttrs (map (lib.removeSuffix ".service") units) (_: {
      overrideStrategy = "asDropin";
      serviceConfig = {
        Restart = "on-failure";
        RestartMode = "direct";
        RestartSec = "1s";
      };
    });
  };

  environment.systemPackages = [ enroll-yubikey ];
  system.build.enrollYubikey = enroll-yubikey;
}
