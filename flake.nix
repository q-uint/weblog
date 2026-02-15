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

      zine = pkgs.stdenv.mkDerivation {
        pname = "zine";
        version = "0.11.2";
        src = pkgs.fetchzip {
          url = "https://github.com/kristoff-it/zine/releases/download/v0.11.2/aarch64-macos.zip";
          sha256 = "sha256-VZT8C7AZoQxMZBf+YxndoZ0cgFmnNOL1bUTMwGuPMHU=";
          stripRoot = false;
        };
        installPhase = ''
          mkdir -p $out/bin
          cp zine $out/bin/zine
          chmod +x $out/bin/zine
        '';
      };
    in
    {
      devShells.${system}.default = pkgs.mkShell {
        buildInputs = [
          zine
        ];
      };
    };
}
