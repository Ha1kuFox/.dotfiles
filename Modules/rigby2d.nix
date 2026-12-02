# Rigby2D — 2D skeletal animation editor, собранный из upstream .deb-релиза
# (Packages/rigby2d). Даёт бинарник rigby2d, desktop-entry и иконки.
{
  config,
  lib,
  pkgs,
  ...
}: let
  rigby2d = pkgs.callPackage ../Packages/rigby2d {};
in {
  config = lib.mkIf (lib.elem "rigby2d" config.mods) {
    environment.systemPackages = [rigby2d];
  };
}
