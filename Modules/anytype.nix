{
  config,
  lib,
  pkgs,
  ...
}: {
  config = lib.mkIf (lib.elem "anytype" config.mods) {
    environment.systemPackages = with pkgs; [
      anytype
    ];
  };
}
