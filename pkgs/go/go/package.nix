# Go from source, bootstrapped with go-bootstrap. cgo goes through our cc
{
  package,
  buildPkgs,
  sources,
}:
package {
  name = "go";
  source = sources.default;
  buildDependencies = [ buildPkgs.go-bootstrap ];
  phases = [
    "toolchain.build"
    "toolchain.install"
  ];
  bin = [
    "go"
    "gofmt"
  ];
  tests.version = "version";
  exports = false;
}
