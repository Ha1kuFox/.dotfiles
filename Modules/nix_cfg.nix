{
  config,
  lib,
  ...
}: {
  config = lib.mkIf (lib.elem "nix_cfg" config.mods) {
    nix.settings = {
      trusted-users = ["root" "@wheel"];
      experimental-features = [
        "nix-command"
        "flakes"
        "pipe-operators"
      ];
      auto-optimise-store = true;
      http-connections = 50;
      show-trace = true;
      builders-use-substitutes = true;
      download-attempts = 2;
      fallback = true;
    };
    nixpkgs.config.allowUnfree = true;
  };
}
