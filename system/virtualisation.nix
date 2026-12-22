{ pkgs, ... }:

{
  environment.systemPackages = [ pkgs.virt-manager ];

  virtualisation = {
    docker = {
      enable = true;
      enableOnBoot = false;
    };
    libvirtd = {
      enable = true;
      qemu = {
        package = pkgs.qemu_kvm;
        swtpm.enable = true;
      };
    };
    spiceUSBRedirection.enable = true;

    vmVariant = {
      virtualisation = {
        memorySize = 16384;
        cores = 8;
        useNixStoreImage = true;
        writableStore = true;
        qemu.options = [
          "-device virtio-vga-gl"
          "-display gtk,gl=on"
          "-audio pa,model=hda"
        ];
      };
    };
  };
}
