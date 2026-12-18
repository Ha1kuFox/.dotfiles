{
  config,
  lib,
  ...
}: {
  config = lib.mkIf (lib.elem "nix_cfg" config.mods) {
    nix.settings = {
      trusted-users = ["root" "@wheel"];
    };
  };
}
