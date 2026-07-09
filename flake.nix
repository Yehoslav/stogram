{
  description = "StoGram — TUI Telegram client";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        notcurses = pkgs.notcurses;
        tdlib = pkgs.tdlib;
      in
      rec {
        packages.default = pkgs.stdenv.mkDerivation {
          pname = "stogram";
          version = "0.1.0";
          src = ./.;

          nativeBuildInputs = [ pkgs.odin pkgs.pkg-config ];
          buildInputs = [ notcurses tdlib ];

          buildPhase = ''
            odin build src/ \
              -out:stogram \
              -debug \
              -ignore-unknown-attributes \
              -extra-linker-flags:"$(pkg-config --libs notcurses notcurses-ffi)"
          '';

          installPhase = ''
            install -Dm755 stogram $out/bin/stogram
          '';
        };

        devShells.default = pkgs.mkShell {
          packages = [ pkgs.odin notcurses tdlib pkgs.gdb pkgs.ols pkgs.pkg-config ];
          shellHook = ''
            echo "StoGram dev shell"
            echo "  odin $(odin version)"
            echo ""
          '';
        };
      });
}
