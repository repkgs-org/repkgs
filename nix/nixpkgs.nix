# The nixpkgs that flake.lock pins, for the entry points without flakes, so both use the same tools
let
  locked = (builtins.fromJSON (builtins.readFile ../flake.lock)).nodes.nixpkgs.locked;
in
fetchTarball {
  url = "https://github.com/NixOS/nixpkgs/archive/${locked.rev}.tar.gz";
  sha256 = locked.narHash;
}
