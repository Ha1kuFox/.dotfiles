{
  config,
  lib,
  pkgs,
  ...
}: let
  # Hide the non-UWSM session in greeters; hyprland-uwsm.desktop still needs
  # hyprland.desktop to resolve and start the compositor.
  hyprlandPackage = pkgs.runCommand "hyprland-${pkgs.hyprland.version}" {
    passthru = {
      inherit (pkgs.hyprland) providedSessions;
      override = _: hyprlandPackage;
      version = pkgs.hyprland.version;
    };
    meta = pkgs.hyprland.meta // {
      outputsToInstall = [ "out" ];
    };
  } ''
    mkdir -p "$out/share"

    for path in ${pkgs.hyprland}/*; do
      name="$(basename "$path")"
      if [ "$name" != share ]; then
        ln -s "$path" "$out/$name"
      fi
    done

    for path in ${pkgs.hyprland}/share/*; do
      name="$(basename "$path")"
      if [ "$name" != wayland-sessions ]; then
        ln -s "$path" "$out/share/$name"
      fi
    done

    mkdir -p "$out/share/wayland-sessions"
    {
      cat ${pkgs.hyprland}/share/wayland-sessions/hyprland.desktop
      echo "NoDisplay=true"
    } > "$out/share/wayland-sessions/hyprland.desktop"
    ln -s ${pkgs.hyprland}/share/wayland-sessions/hyprland-uwsm.desktop \
      "$out/share/wayland-sessions/hyprland-uwsm.desktop"
  '';

  # Avoid rebuilding the portal package just to point it at the wrapper.
  portalPackage = pkgs.xdg-desktop-portal-hyprland // {
    override = _: portalPackage;
  };
in {
  config = lib.mkIf (lib.elem "hypr" config.mods) {
    programs = {
      hyprland = {
        enable = true;
        withUWSM = true;
        package = hyprlandPackage;
        portalPackage = portalPackage;
      };
    };

    xdg = {
      mime = {
        enable = true;
        defaultApplications = {
          "x-scheme-handler/http" = "firefox.desktop";
          "x-scheme-handler/https" = "firefox.desktop";
        };
      };
      portal = {
        enable = true;
        xdgOpenUsePortal = true;
        extraPortals = [
          pkgs.xdg-desktop-portal-hyprland
          pkgs.xdg-desktop-portal-gtk
        ];
        configPackages = [pkgs.hyprland];
      };
    };

    environment.systemPackages = with pkgs; [
      kdePackages.polkit-kde-agent-1
      kdePackages.dolphin
      kdePackages.kdegraphics-thumbnailers # for images, pdf and .blend

      # Чтобы работал выбор файлов в некоторых прогах
      gsettings-desktop-schemas
      # Фолбэк для rfd, если портал недоступен
      zenity
    ];
  };
}
