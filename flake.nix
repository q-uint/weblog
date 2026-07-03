{
  description = "weblog.0x51.dev";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      systems = [ "aarch64-darwin" "x86_64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f system);

      # Zig pinned to build.zig.zon's minimum_zig_version, fetched from the
      # tsimnet mirror (ziglang.org keeps only recent nightlies).
      zigVersion = "0.17.0-dev.857+2b2b85c5f";
      zigPlatform = {
        "x86_64-linux" = {
          name = "x86_64-linux";
          hash = "sha256-VJia/PIs+EMM6RErOQ7GMuWUI5p1w/5ia0U4F0jXLiM=";
        };
        "aarch64-darwin" = {
          name = "aarch64-macos";
          hash = "sha256-4EpSe6bRCHnP8SEFy9STg0fDGlQjpLpNjJB9dZUhFo8=";
        };
      };
    in
    {
      devShells = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};

          zig = pkgs.stdenvNoCC.mkDerivation {
            pname = "zig";
            version = zigVersion;
            src = pkgs.fetchurl {
              url = "https://zig-mirror.tsimnet.eu/zig/zig-${zigPlatform.${system}.name}-${zigVersion}.tar.xz";
              hash = zigPlatform.${system}.hash;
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
            rev = "c6ce0b0f268151185026cf8ac760b886aa5a94a1";
            hash = "sha256-FtpVUnadET0k3Jiy1QZiQn1hFkTWhpQcvRO2Iad9MEs=";
          };

          # Fixed-output derivation: fetch the whole transitive Zig package tree
          # once and capture it as $out/p. Source only, so the hash is identical
          # across systems. Network is only allowed here.
          zineDeps = pkgs.stdenvNoCC.mkDerivation {
            pname = "zine-deps";
            version = "0.11.2-fork";
            src = zineSrc;
            nativeBuildInputs = [
              zig
              pkgs.cacert
              pkgs.git
            ];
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
            outputHash = "sha256-yNeTV1iWge3eKvS1hPDhlaywOm3BqocWa5qh/Zz0fN0=";
          };

          zine = pkgs.stdenv.mkDerivation {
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
          default = pkgs.mkShell {
            buildInputs = [
              zig
              zine
              pkgs.librsvg
            ];
          };
        }
      );
    };
}
