{ package, buildPkgs }:
package {
  name = "python-colorama";
  uses = [ "python" ];
  python.backend = "hatchling";
  python.module = "colorama";
  buildDependencies = [
    buildPkgs.python-hatchling
  ];
}
