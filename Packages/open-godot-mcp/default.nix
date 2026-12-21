# open-godot-mcp-server: MCP server bridging DSH and the Godot editor plugin.
# Built from the upstream release tag so the server is a Nix store path
# instead of a per-user `cargo install` that needs a linker at runtime.
{
  lib,
  rustPlatform,
  fetchFromGitHub,
}:
rustPlatform.buildRustPackage {
  pname = "open-godot-mcp-server";
  version = "0.1.2";

  src = fetchFromGitHub {
    owner = "OneStepAt4time";
    repo = "open-godot-mcp";
    rev = "v0.1.2";
    hash = "sha256-yA5E9xZ16wwwHXZ/j74oemvn3LUO0gOZBpVd98SHtcw=";
  };

  # Upstream returns screenshots as base64 inside a text JSON result. Emit a
  # standard MCP image content block instead so DSH can normalize, cache, and
  # bound the image instead of carrying the base64 payload in model context.
  patches = [./image-content.patch];

  cargoHash = "sha256-44A7xy51VX5PIzyzHcpcyySdupoUm28WSRaivdipUd8=";

  meta = {
    description = "Open-source MCP server for the Godot Editor";
    homepage = "https://github.com/OneStepAt4time/open-godot-mcp";
    license = lib.licenses.mit;
    mainProgram = "open-godot-mcp-server";
  };
}
