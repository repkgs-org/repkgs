# GHC -jsem tokens served from jigd slots (builder/systems/cabal.star runs cabal under it)
{ package }:
package {
  name = "jsem";
  # POSIX semaphores and flock
  platforms.posix = true;
  version = "1";
  source = ./src;
  phases = [
    {
      name = "build";
      run = ''
        # the same default jig has: the daemon socket in the state dir next to the store
        flags=(
          -std=c++26 -O2 -Wall -Wextra -Werror -UNDEBUG
          -DJSEM_DEFAULT_SOCK=\"$(dirname $NIX_STORE)/var/nix/jigd/socket\"
          broker.cc
        )
        if test $testsRun = true; then
          c++ $flags jsem_test.cc -o jsem_test
          ./jsem_test
        fi
        mkdir -p $out/bin
        c++ $flags main.cc -o $out/bin/jsem
      '';
    }
  ];
  tests.version = false;
}
