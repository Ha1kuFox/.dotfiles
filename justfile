default:
    just --help

switch:
    sudo nixos-rebuild switch --flake "path:{{justfile_directory()}}" --diff --option substituters "https://cache.nixos.org"

clean:
    sudo nix-collect-garbage -d

format:
    find . -name "*.qml" -exec qmlformat -i {} \;
    alejandra .

check:
    nix flake check --no-build
