{ package, buildPkgs }:
package {
  name = "python-pygments";
  uses = [ "python" ];
  python.backend = "hatchling";
  python.module = "pygments";
  buildDependencies = [
    buildPkgs.python-hatchling
  ];
}
