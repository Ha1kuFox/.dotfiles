{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  system = pkgs.stdenv.hostPlatform.system;
in {
  config = lib.mkIf (lib.elem "hushmic" config.mods) {
    environment.systemPackages = [
      inputs.hushmic-nix.packages.${system}.default
    ];
  };
}
