{
  package,
  buildPkgs,
  platform,
  on,
}:
package {
  name = "python-markupsafe";
  uses = [ "python" ];
  python.module = "markupsafe";
  # cross: setuptools takes the suffix (and its x86_64) from the build machine's python, and the
  # target's python then does not find _speedups. Each python on Linux also loads a plain .so
  env = on platform.cross { SETUPTOOLS_EXT_SUFFIX = ".so"; };
  sys = [ ]; # uv.lock names pyyaml (libyaml) only for the development tools
  buildDependencies = [ buildPkgs.python-setuptools ];
}
