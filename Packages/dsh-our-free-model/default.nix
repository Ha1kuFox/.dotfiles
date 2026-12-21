# The Our Free Model DSH plugin is published as a prebuilt npm tarball (its
# client half is already bundled). Unpack it into the layout DSH expects for
# an installation-owned bundle; Modules/dsh.nix embeds it into the dsh
# package's node_modules so no profile-local pnpm install is involved.
{
  lib,
  stdenvNoCC,
  fetchurl,
}:
stdenvNoCC.mkDerivation {
  pname = "dsh-our-free-model";
  version = "3.1.3";

  src = fetchurl {
    url = "https://github.com/Ebony-Vinyl/dsh-our-free-model/releases/download/v3.1.3/dsh-our-free-model-3.1.3.tgz";
    hash = "sha256-k5kv6tS2aviP7d8jasdYWpBlNVyZdNuJYQAk9FHmvEQ=";
  };

  sourceRoot = "package";

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib/node_modules/dsh-our-free-model"
    cp -r . "$out/lib/node_modules/dsh-our-free-model"
    runHook postInstall
  '';

  dontFixup = true;

  meta = {
    description = "Our Free Model DSH plugin";
    homepage = "https://github.com/Ebony-Vinyl/dsh-our-free-model";
    license = lib.licenses.mit;
  };
}
