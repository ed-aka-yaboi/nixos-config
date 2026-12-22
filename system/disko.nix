{ config, ... }:
let
  inherit (config.my) disk;
in
{
  disko.devices = {
    disk = {
      ${disk} = {
        type = "disk";
        device = "/dev/${disk}";
        content = {
          type = "gpt";
          partitions = {
            boot = {
              name = "boot";
              size = "1M";
              type = "EF02";
            };
            esp = {
              size = "500M";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot/efi";
                # root only: it holds systemd-boot's random seed
                mountOptions = [ "umask=0077" ];
              };
            };
            luks = {
              end = "-32G";
              content = {
                type = "luks";
                name = "crypted";
                settings.allowDiscards = true;
                passwordFile = "/tmp/secret.key";
                content = {
                  type = "filesystem";
                  format = "ext4";
                  mountpoint = "/";
                };
              };
            };
            # LUKS (not a random key) so a hibernation image survives the
            # reboot. Give it the root passphrase: systemd initrd caches it
            # and unlocks both volumes from a single prompt.
            encryptedSwap = {
              size = "100%";
              content = {
                type = "luks";
                name = "cryptswap";
                settings.allowDiscards = true;
                passwordFile = "/tmp/secret.key";
                content = {
                  type = "swap";
                  resumeDevice = true;
                };
              };
            };
          };
        };
      };
    };
  };
}
