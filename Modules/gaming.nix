{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: {
  # Per nixpkgs guidance conditional imports depending on `config` are not
  # allowed — import unconditionally and gate the effect with mkIf instead.
  # All current hosts enable "gaming", so behavior is unchanged.
  imports = [
    inputs.chaotic.nixosModules.default
    inputs.nix-flatpak.nixosModules.nix-flatpak
  ];

  config = lib.mkIf (lib.elem "gaming" config.mods) {
    chaotic.nyx.cache.enable = false;

    # Steam
    programs = {
      gamescope = {
        enable = true;
        capSysNice = true;
      };
      gamemode.enable = true;
      steam = {
        enable = true;
        remotePlay.openFirewall = true;
        dedicatedServer.openFirewall = true;
      };
    };

    services.flatpak = {
      enable = true;
      packages = [
        # Roblox client
        "org.vinegarhq.Sober"
      ];
      # Auto-update so roblox isnt outdated
      update.auto = {
        enable = true;
        onCalendar = "weekly";
      };
    };

    # Fix gamepads
    services = {
      udev = {
        packages = with pkgs; [
          game-devices-udev-rules
        ];
      };
    };
    hardware = {
      uinput.enable = true;
      steam-hardware.enable = true;
    };

    # Minecraft
    networking.firewall = {
      allowedUDPPorts = [4445 25565 24454 14613]; # LAN world broadcast
      allowedTCPPorts = [25565 14613 24454]; # LAN world connection
    };
    environment.systemPackages = let
      # Usage: gs-upscale <game command...>
      # Resolution: GSW/GSH (game), GSW_OUT/GSH_OUT (output).
      # Options: GSF, GSFPS, GS_BACKEND, GS_VK_DEVICE, GS_MESA_DEVICE,
      # GS_DRI_PRIME, GS_SDL_VIDEODRIVER.
      gs-upscale = pkgs.writeShellScriptBin "gs-upscale" ''
        set -euo pipefail
        w="''${GSW:-1280}"
        h="''${GSH:-720}"
        wo="''${GSW_OUT:-1920}"
        ho="''${GSH_OUT:-1080}"
        filter="''${GSF:-fsr}"
        fps="''${GSFPS:-}"
        backend="''${GS_BACKEND:-}"
        extra=()
        if [ -n "$backend" ]; then
          extra+=( --backend "$backend" )
        fi
        if [ -n "''${GS_VK_DEVICE:-}" ]; then
          extra+=( --prefer-vk-device "$GS_VK_DEVICE" )
        fi
        if [ -n "$fps" ]; then
          extra+=( --framerate-limit "$fps" )
        fi
        if [ "$backend" = "sdl" ]; then
          export SDL_APP_ID=gamescope
          if [ -n "''${WAYLAND_DISPLAY:-}" ]; then
            export SDL_VIDEODRIVER="''${GS_SDL_VIDEODRIVER:-wayland}"
          fi
        fi
        if [ -n "''${GS_MESA_DEVICE:-}" ]; then
          export MESA_VK_DEVICE_SELECT="$GS_MESA_DEVICE"
        fi
        export DRI_PRIME="''${GS_DRI_PRIME:-1}"
        exec ${pkgs.gamescope}/bin/gamescope \
          -W "$wo" -H "$ho" -w "$w" -h "$h" \
          -F "$filter" -f "''${extra[@]}" -- "$@"
      '';
    in with pkgs; [
      gamescope
      gamemode
      mangohud
      gs-upscale
      (prismlauncher.override {
        jdks = [
          temurin-bin-8
          temurin-bin-17
          temurin-bin-21
        ];
        additionalPrograms = [ffmpeg];
      })
      r2modman
      ffmpeg
    ];
  };
}
