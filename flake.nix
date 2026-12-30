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
        # TDLib is vendored prebuilt in vendor/tdlib/lib (libtdjson.so.1.8.65)
        # so nix and non-nix builds link the exact same version. The binary
        # carries an $ORIGIN rpath; install ships the .so beside it.
      in
      rec {
        packages.default = pkgs.stdenv.mkDerivation {
          pname = "stogram";
          version = "0.1.0";
          src = ./.;

          nativeBuildInputs = [ pkgs.odin pkgs.pkg-config ];
          buildInputs = [ notcurses ];

          # vendor:lua/5.4 links its static archive with an absolute `-l:` path;
          # gold handles that directly (GNU ld.bfd via the Nix wrapper does not).
          buildPhase = ''
            odin build src/ \
              -out:stogram \
              -debug \
              -ignore-unknown-attributes \
              -extra-linker-flags:"-fuse-ld=gold -L$PWD/vendor/tdlib/lib -ltdjson -Wl,-rpath,\$ORIGIN $(pkg-config --libs notcurses notcurses-ffi)"
          '';

          doCheck = true;
          checkPhase = ''
            runHook preCheck
            odin test src -ignore-unknown-attributes \
              -extra-linker-flags:"-fuse-ld=gold -L$PWD/vendor/tdlib/lib -ltdjson -Wl,-rpath,$PWD/vendor/tdlib/lib $(pkg-config --libs notcurses notcurses-ffi)"
            odin test src/tui_layout -ignore-unknown-attributes \
              -extra-linker-flags:"-fuse-ld=gold $(pkg-config --libs notcurses notcurses-ffi)"
            runHook postCheck
          '';

          installPhase = ''
            install -Dm755 stogram $out/bin/stogram
            cp vendor/tdlib/lib/libtdjson.so.1.8.65 $out/bin/
          '';
        };

        devShells.default = pkgs.mkShell {
          # Interactive `odin run` links against the store's tdlib (1.8.65,
          # same major as the vendored copy); production builds always use
          # the vendored one.
          packages = [ pkgs.odin notcurses pkgs.tdlib pkgs.gdb pkgs.ols pkgs.pkg-config ];
          shellHook = ''
            echo "StoGram dev shell"
            echo "  odin $(odin version)"
            echo ""
          '';
        };
      });
}
