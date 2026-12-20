{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  # Build dsh directly from the llm-agents package definition. Using
  # `inputs.llm-agents.packages.${pkgs.system}.dsh` evaluates every package in
  # that flake, and some of them (e.g. autolith) fetch sources with
  # builtins.fetchTree at evaluation time. That makes evaluation depend on
  # network access — under `sudo` the proxy env is stripped and the rebuild
  # silently hangs before printing anything.
  dsh = pkgs.callPackage (inputs.llm-agents.outPath + "/packages/dsh/package.nix") {
    flake = inputs.llm-agents;
    mkUpdater = import (inputs.llm-agents.outPath + "/lib/mk-updater.nix") {inherit (pkgs) lib;};
    versionCheckHomeHook = pkgs.callPackage (inputs.llm-agents.outPath + "/packages/versionCheckHomeHook/package.nix") {};
  };

  # Build the upstream server once per user, outside the immutable Nix store.
  openGodotMcp = pkgs.writeShellScriptBin "open-godot-mcp-server" ''
    set -euo pipefail

    install_root="''${XDG_DATA_HOME:-''${HOME}/.local/share}/dsh-tools/open-godot-mcp"
    server="''${install_root}/bin/open-godot-mcp-server"

    if [ ! -x "''${server}" ]; then
      mkdir -p "''${install_root}"
      export PATH="${lib.makeBinPath [pkgs.cargo pkgs.rustc pkgs.git]}"
      export RUSTC="${pkgs.rustc}/bin/rustc"
      cargo install \
        --git https://github.com/OneStepAt4time/open-godot-mcp.git \
        --tag v0.1.2 \
        --locked \
        --root "''${install_root}" \
        --bin open-godot-mcp-server
    fi

    exec "''${server}" "$@"
  '';

  # Keep the regular dsh command, but apply this repo-managed MCP overlay
  # to every DSH profile/entry mode.
  dshWithGodot = pkgs.writeShellScriptBin "dsh" ''
    exec ${dsh}/bin/dsh \
      --patch ${../Configs/dsh/cordis.patch.yml} \
      "$@"
  '';
in {
  config = lib.mkIf (lib.elem "dsh" config.mods) {
    environment.systemPackages = [
      dshWithGodot
      openGodotMcp
      pkgs.uv
      pkgs.cargo
      pkgs.rustc
      pkgs.git
    ];
  };
}
