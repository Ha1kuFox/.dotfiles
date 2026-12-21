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

  openGodotMcp = pkgs.callPackage ../Packages/open-godot-mcp {};

  # Install the Our Free Model plugin as an installation-owned DSH bundle.
  # DSH resolves installation bundles before profile copies, so the plugin no
  # longer needs a per-profile pnpm dependency or a vendored tarball.
  ourFreeModel = pkgs.callPackage ../Packages/dsh-our-free-model {};

  dshWithOurFreeModel = dsh.overrideAttrs (old: {
    postInstall =
      (old.postInstall or "")
      + ''
        ofm="$out/lib/node_modules/@deepseek-ai/dsh/node_modules/dsh-our-free-model"
        cp -r ${ourFreeModel}/lib/node_modules/dsh-our-free-model "$ofm"
        ${pkgs.jq}/bin/jq \
          --arg spec "file:${ourFreeModel}/lib/node_modules/dsh-our-free-model" \
          '.dependencies["dsh-our-free-model"] = $spec' \
          "$out/lib/node_modules/@deepseek-ai/dsh/package.json" \
          > "$out/lib/node_modules/@deepseek-ai/dsh/package.json.tmp"
        mv "$out/lib/node_modules/@deepseek-ai/dsh/package.json.tmp" \
          "$out/lib/node_modules/@deepseek-ai/dsh/package.json"
      '';
  });

  # uvx must use a Nix-provided Python: uv's downloaded CPython is built for
  # generic Linux and cannot start on NixOS. The upstream project also allows
  # mcp 2.x while still importing the removed `mcp.server.fastmcp` module, so
  # pin the 1.x line until upstream supports mcp 2. The PyPI wheels (numpy and
  # onnxruntime among them) also load libstdc++ and zlib at runtime, which a
  # Nix Python does not put on its own dlopen search path.
  godotDocsMcp = pkgs.writeShellApplication {
    name = "godot-docs-mcp";
    runtimeInputs = [pkgs.git pkgs.uv];
    text = ''
      export UV_PYTHON_DOWNLOADS=never
      export UV_PYTHON_PREFERENCE=only-system
      export LD_LIBRARY_PATH="${lib.makeLibraryPath [pkgs.stdenv.cc.cc.lib pkgs.zlib]}''${LD_LIBRARY_PATH:+:''${LD_LIBRARY_PATH}}"
      # Pin the documentation server revision so tool behavior and prompt
      # defaults do not change silently between rebuilds.
      exec uvx \
        --python ${pkgs.python312}/bin/python3 \
        --with 'mcp[cli]<2' \
        --from git+https://github.com/NagoDaniel/godot_mcp@0729e408faa7122e64a751c813ebbc7934dad8e8 \
        godot-docs-mcp "$@"
    '';
  };

  # Keep the regular dsh command, but apply this repo-managed MCP overlay
  # to every DSH profile/entry mode.
  dshWithGodot = pkgs.writeShellScriptBin "dsh" ''
    exec ${dshWithOurFreeModel}/bin/dsh \
      --patch ${../Configs/dsh/cordis.patch.yml} \
      "$@"
  '';
in {
  config = lib.mkIf (lib.elem "dsh" config.mods) {
    environment.systemPackages = [
      dshWithGodot
      openGodotMcp
      godotDocsMcp
      pkgs.uv
      pkgs.git
      # DSH's plugin manager shells out to pnpm for update checks and
      # installing/removing profile plugins; without it those fail with
      # `spawn pnpm ENOENT`.
      pkgs.pnpm
      pkgs.nodejs
    ];

    # DSH loads user-global instructions from $DSH_HOME/AGENTS.md. Keep the
    # source in this dotfiles repository and expose it at the path DSH reads.
    systemd.tmpfiles.rules = [
      "d /home/user/.dsh 0700 user users -"
      "L+ /home/user/.dsh/AGENTS.md - - - - ${../Configs/dsh/AGENTS.md}"
    ];
  };
}
