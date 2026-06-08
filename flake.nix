{
  description = "weblog.0x51.dev";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      system = "aarch64-darwin";
      pkgs = nixpkgs.legacyPackages.${system};

      zig = pkgs.stdenvNoCC.mkDerivation {
        pname = "zig";
        version = "0.16.0";
        src = pkgs.fetchurl {
          url = "https://ziglang.org/download/0.16.0/zig-aarch64-macos-0.16.0.tar.xz";
          sha256 = "sha256-sj1w3qqHm1wtSG7TMW9+qlPoSs9vycx0feFSRQ1AFIk=";
        };
        dontConfigure = true;
        dontBuild = true;
        dontFixup = true;
        installPhase = ''
          mkdir -p $out/bin $out/lib
          cp -r lib/* $out/lib/
          cp zig $out/bin/zig
        '';
      };

      # Pinned to the same fork+commit as build.zig.zon's `zine` dependency.
      zineSrc = pkgs.fetchgit {
        url = "https://github.com/q-uint/zine";
        rev = "eac08713d063586c161fca211533fea77c074b22";
        hash = "sha256-ilR1aIPR8DP/tGsTuHvuMM+aOObzOmljng5Ioyqr7Ls=";
      };

      # Fixed-output derivation: fetch the whole transitive Zig package tree once
      # and capture it as $out/p. Network is only allowed here.
      zineDeps = pkgs.stdenvNoCC.mkDerivation {
        pname = "zine-deps";
        version = "0.11.2-fork";
        src = zineSrc;
        nativeBuildInputs = [ zig pkgs.cacert pkgs.git ];
        dontConfigure = true;
        buildPhase = ''
          export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
          mkdir -p "$ZIG_GLOBAL_CACHE_DIR"
          zig build --fetch=all
        '';
        installPhase = ''
          mkdir -p $out
          cp -r "$ZIG_GLOBAL_CACHE_DIR/p" $out/p
        '';
        outputHashMode = "recursive";
        outputHashAlgo = "sha256";
        outputHash = "sha256-IDz9eNl6dr10sZJIldWAS8advL2LEto0X728y9/NIcc=";
      };

      zine = pkgs.stdenvNoCC.mkDerivation {
        pname = "zine";
        version = "0.11.2-fork";
        src = zineSrc;
        nativeBuildInputs = [ zig ];
        dontConfigure = true;
        buildPhase = ''
          export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
          mkdir -p "$ZIG_GLOBAL_CACHE_DIR"
          cp -r ${zineDeps}/p "$ZIG_GLOBAL_CACHE_DIR/p"
          chmod -R u+w "$ZIG_GLOBAL_CACHE_DIR/p"
          zig build -Doptimize=ReleaseFast
        '';
        installPhase = ''
          mkdir -p $out/bin
          cp zig-out/bin/zine $out/bin/zine
        '';
      };

    in
    {
      devShells.${system}.default = pkgs.mkShell {
        buildInputs = [
          zig
          zine
          pkgs.librsvg
        ];
      };
    };
}
