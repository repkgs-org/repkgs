# gn has no releases: Debian's snapshot tarball of gn.googlesource.com
{ package, buildPkgs }:
let
  inherit (builtins.fromTOML (builtins.readFile ./sources.toml)) pin;
  rev = builtins.head (builtins.match ".*[.]([0-9a-f]+)" pin.version);
in
package {
  name = "gn";
  # gen.py picks posix sources unless the host is windows
  platforms.posix = true;
  buildDependencies = [
    buildPkgs.cpython
    buildPkgs.ninja
  ];
  phases = [
    {
      name = "build";
      run = ''
        b.run {
          [[
            python3 build/gen.py --no-last-commit-position --no-strip --no-static-libstdc++ --allow-warnings
              --out-path=?
          ]],
          b.build,
          cwd = b.src,
        };
        (b.build / "last_commit_position.h"):write([[
        #define LAST_COMMIT_POSITION_NUM ${toString pin.position}
        #define LAST_COMMIT_POSITION "${toString pin.position} (${rev})"
        ]])
        b.run { "ninja -C ? -j? gn", b.build, b.njobs }
      '';
    }
  ];
  install."bin/gn" = "../build/gn";
  tests.version = false; # prints the commit position, not a version
}
