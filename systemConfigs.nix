{
  thinkpad = {
    systemImports = { nixos-hardware, ... }: {
      imports = [
        ./hardware/thinkpad.nix
        nixos-hardware.nixosModules.lenovo-thinkpad-t14-amd-gen3
      ];
    };
    config = {
      user = "sigkill";
      email = "37976322+ed-aka-yaboi@users.noreply.github.com";
      isNvidia = false;
    };
  };

  pc = {
    systemImports = { nixos-hardware, ... }: {
      imports =
        with nixos-hardware.nixosModules;
        [
          common-gpu-nvidia
          common-cpu-amd
          common-pc
          common-pc-ssd

          {
            hardware.nvidia.prime.offload.enable = false;
            services.openssh.enable = true;
          }

          ./system/diskoTemplate.nix
        ];
    };
    config = {
      user = "sigkill";
      email = "37976322+ed-aka-yaboi@users.noreply.github.com";
      isNvidia = true;
      services.disko.disk = "nvme1n1";
    };
  };
}
