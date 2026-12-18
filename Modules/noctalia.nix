{
  config,
  lib,
  inputs,
  pkgs,
  ...
}: {
  imports = [
    inputs.noctalia.nixosModules.default
  ];

  config = lib.mkIf (lib.elem "noctalia" config.mods) {
    programs.noctalia = {
      enable = true;
      systemd.enable = true;
      recommendedServices.enable = true;
    };

    environment.systemPackages = [pkgs.hyprpicker pkgs.gpu-screen-recorder];

    services.displayManager.noctalia-greeter = {
      enable = true;
      passwordlessSyncUsers = ["user"];
      settings = {
        cursor.size = 24;
        keyboard.layout = "us";
      };
      cursorTheme = {
        package = pkgs.bibata-cursors;
        name = "Bibata-Modern-Ice";
      };
    };
  };
}
