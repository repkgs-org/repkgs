# nixbot builds .#checks (nix/checks.nix), .#packages is the whole set. The package set itself is
# default.nix and takes no inputs; nixpkgs is what treefmt and the seed build already use.
{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  # only herculesCI/effects-lib.nix: as a flake it would lock its own inputs here
  inputs.nixbot = {
    url = "github:Mic92/nixbot";
    flake = false;
  };

  outputs =
    { nixpkgs, nixbot, ... }:
    let
      # aarch64-linux once its seed nar is uploaded (pkgs/se/seed/upload.star)
      systems = [ "x86_64-linux" ];
      each = f: nixpkgs.lib.genAttrs systems f;
    in
    {
      herculesCI = import ./nix/effects.nix { inherit nixpkgs nixbot; };
      packages = each (
        system:
        import ./default.nix { inherit system; }
        // {
          nix = import ./nix/nix { pkgs = nixpkgs.legacyPackages.${system}; };
        }
      );
      # `repkgs.lib.<system>.mkShell { packages = [ … ]; }` for a flake that wants a dev shell of
      # this set's tools. Per system, because a package of the set is.
      lib = each (
        system:
        let
          s = import ./nix/set.nix { inherit system; };
        in
        {
          inherit (s) mkShell mkShellNoCC;
        }
      );
      checks = each (system: import ./nix/checks.nix { inherit system nixpkgs; });
      formatter = each (system: import ./treefmt.nix { pkgs = nixpkgs.legacyPackages.${system}; });
      devShells = each (system: {
        default = import ./shell.nix { pkgs = nixpkgs.legacyPackages.${system}; };
      });
    };
}
