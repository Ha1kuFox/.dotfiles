{pkgs, lib, ...}: {
  imports = [
    ./hardware.nix
    ./modules.nix
  ];

  environment.variables.GS_MESA_DEVICE = "1002:6606";

  # Keep Steam UI on the Intel iGPU; games run on the AMD GPU via gs-upscale.
  programs.steam.package = pkgs.steam.override {
    extraEnv = {
      MESA_VK_DEVICE_SELECT = "8086:0416";
      DRI_PRIME = "0";
      GS_MESA_DEVICE = "1002:6606";
      AMD_VULKAN_ICD = "RADV";
      RADV_PERFTEST = "gpl";
      GS_BACKEND = "sdl";
    };
  };

  environment.systemPackages = with pkgs; [
    pciutils
  ];
}
