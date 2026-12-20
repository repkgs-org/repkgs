{
  package,
  pkgs,
  buildPkgs,
  platform,
  on,
}:
package {
  name = "flex";
  # needs <regex.h>
  platforms.posix = true;
  uses = [ "autotools" ];
  bootstrapTools = true;
  buildDependencies = [ buildPkgs.m4 ];
  dependencies = [ pkgs.m4 ];
  autotools.flags = [
    "ac_cv_path_M4=${pkgs.m4}/bin/m4"
    # skip the stage1flex bootstrap dance, scan.c ships in the tarball
    "--disable-bootstrap"
  ];
  # 2.7 runs m4 at build time for the skeletons. config.h keeps the target's m4 for run time
  autotools.makeFlags = on platform.cross [ "m4=${buildPkgs.m4}/bin/m4" ];
  tests.run = false; # bison + full autotools
}
