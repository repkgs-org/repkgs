{ package, buildPkgs }:
package {
  name = "python-iniconfig";
  uses = [ "python" ];
  python.module = "iniconfig";
  buildDependencies = [
    buildPkgs.python-setuptools
    buildPkgs.python-setuptools-scm
  ];
}
