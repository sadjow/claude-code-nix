{
  description = "Nix package for Claude Code - AI coding assistant in your terminal";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    # Nixpkgs 26.11 removed the Intel macOS package set.
    nixpkgs-darwin.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";
    systems.url = "github:nix-systems/default";
  };

  outputs =
    { self
    , nixpkgs
    , nixpkgs-darwin
    , systems
    }:
    let
      inherit (nixpkgs) lib;
      intelMac = "x86_64-darwin";
      # nix-systems no longer lists Intel macOS among its default systems.
      supportedSystems = lib.unique (import systems ++ [ intelMac ]);
      eachSystem = f: lib.foldl' lib.recursiveUpdate { } (map f supportedSystems);

      overlay = final: prev: {
        claude-code = final.callPackage ./package.nix { };
      };
    in
    eachSystem
      (system:
      let
        pkgs = import (if system == intelMac then nixpkgs-darwin else nixpkgs) {
          inherit system;
          config = {
            allowUnfree = true;
          } // lib.optionalAttrs (system == intelMac) {
            # Silence the warning that Nixpkgs 26.05 prints on every evaluation. The README says when support ends.
            allowDeprecatedx86_64Darwin = true;
          };
          overlays = [ overlay ];
        };
      in
      {
        packages.${system} = {
          default = pkgs.claude-code;
          claude-code = pkgs.claude-code;
        };

        apps.${system} = {
          default = {
            type = "app";
            program = "${pkgs.claude-code}/bin/claude";
          };
          claude-code = {
            type = "app";
            program = "${pkgs.claude-code}/bin/claude";
          };
        };

        checks.${system}.claude-code = pkgs.claude-code;

        devShells.${system}.default = pkgs.mkShell {
          buildInputs = with pkgs; [
            nixpkgs-fmt
            nix-prefetch-git
            cachix
            jq
            (python3.withPackages (ps: [ ps.pyyaml ]))
          ];
        };
      }) // {
      overlays.default = overlay;
    };
}
