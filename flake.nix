# nixbot builds `checks` (nix/checks.nix), `packages` is the whole set. default.nix takes no inputs. nixpkgs is
# only for development tools, the seed and the patched Nix
{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  # Only provides herculesCI/effects-lib.nix. As a flake it would add its own inputs to our lock file
  inputs.nixbot = {
    url = "github:Mic92/nixbot";
    flake = false;
  };

  outputs =
    { nixpkgs, nixbot, ... }:
    let
      # The build machines that CI covers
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
      # For flakes that want a shell with this set's tools: `repkgs.lib.<system>.mkShell { packages = [ … ]; }`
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
