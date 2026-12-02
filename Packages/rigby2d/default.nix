# Rigby2D: open-source 2D skeletal animation editor (Tauri 2).
#
# Upstream publishes Linux only as a prebuilt .deb/AppImage, so this packages
# the .deb from the GitHub release. The binary embeds the frontend (Vite build)
# and all app resources, and dynamically links the system WebKitGTK 4.1/GTK3
# stack (same ABI as nixpkgs' webkitgtk_4_1).
#
# Bump: change `version`, then
#   nix run nixpkgs#nix-prefetch-url -- --type sha256 \
#     https://github.com/jaisurya-dev-art/rigby2d/releases/download/v${version}/Rigby2D_${version}_amd64.deb
# and convert to SRI with `nix hash convert --to sri --hash-algo sha256 <hash>`.
{
  lib,
  stdenv,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  wrapGAppsHook3,
  # Direct DT_NEEDED libraries. webkitgtk_4_1 brings libsoup-3.0,
  # javascriptcoregtk-4.1 and the rest of the WebKit stack with it.
  gtk3,
  webkitgtk_4_1,
  libsoup_3,
  glib,
  dbus,
  cairo,
  pango,
  gdk-pixbuf,
  # WebKitGTK uses GStreamer for <audio>/<video>/MediaRecorder. The app's
  # lip-sync and WebM preview/export need the base + good plugin sets (only
  # gstreamer + plugins-base are in WebKit's own closure); libav adds the
  # usual imported-media decoders. The gstreamer setup hook exports
  # GST_PLUGIN_SYSTEM_PATH_1_0 for the wrapper.
  gst_all_1,
  # dlopen()ed at runtime by WebKit's compositor (not DT_NEEDED entries).
  libglvnd,
  vulkan-loader,
}: let
  version = "0.6.2";
in
  stdenv.mkDerivation {
    pname = "rigby2d";
    inherit version;

    src = fetchurl {
      url = "https://github.com/jaisurya-dev-art/rigby2d/releases/download/v${version}/Rigby2D_${version}_amd64.deb";
      hash = "sha256-TRN0gVYJfCAypRTKaSfNt/h4MR1E1LVXbWh77MQEPiY=";
    };

    nativeBuildInputs = [
      dpkg
      autoPatchelfHook
      wrapGAppsHook3
    ];

    buildInputs = [
      gtk3
      webkitgtk_4_1
      libsoup_3
      glib
      dbus
      cairo
      pango
      gdk-pixbuf
      libglvnd
      vulkan-loader
      gst_all_1.gst-plugins-base
      gst_all_1.gst-plugins-good
      gst_all_1.gst-libav
    ];

    # The release is an `ar` archive wrapping data.tar.gz, which unpackPhase
    # does not know how to handle; extract it with dpkg in installPhase.
    dontUnpack = true;
    dontConfigure = true;
    dontBuild = true;
    dontCheck = true;

    installPhase = ''
      runHook preInstall

      dpkg-deb -x $src unpack

      mkdir -p $out/bin $out/share
      install -Dm755 unpack/usr/bin/rigby2d $out/bin/rigby2d
      cp -r unpack/usr/share/applications $out/share/
      cp -r unpack/usr/share/icons $out/share/

      runHook postInstall
    '';

    # WebKitGTK dlopen()s the GL/Vulkan stack, so autoPatchelf cannot see it.
    appendRunpaths = [
      "${libglvnd}/lib"
      "${vulkan-loader}/lib"
    ];

    meta = {
      description = "Open-source 2D skeletal animation editor for games, films and interactive experiences";
      homepage = "https://rigby2d.com";
      downloadPage = "https://github.com/jaisurya-dev-art/rigby2d/releases";
      license = [
        lib.licenses.mit
        lib.licenses.asl20
      ];
      mainProgram = "rigby2d";
      platforms = ["x86_64-linux"];
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    };
  }
