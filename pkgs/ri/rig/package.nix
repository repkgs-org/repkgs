# the Starlark interpreter for build scripts. build.nix builds the same source before the set has a Go
{ package }:
package {
  name = "rig";
  version = "0";
  source = ./src;
  uses = [ "go" ];
  go.cgo = false;
  tests.version = false; # no --version yet
}
