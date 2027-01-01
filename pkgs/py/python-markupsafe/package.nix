{ package, buildPkgs }:
package {
  name = "python-markupsafe";
  uses = [ "python" ];
  python.module = "markupsafe";
  sys = [ ]; # uv.lock names pyyaml (libyaml) only for the development tools
  buildDependencies = [ buildPkgs.python-setuptools ];
}
