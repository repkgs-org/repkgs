# GHC -jsem tokens served from jigd slots (builder/systems/cabal.luau runs cabal under it)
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
        -- the same default jig has: the daemon socket in the state dir next to the store
        local socket = `-DJSEM_DEFAULT_SOCK="{b.store.parent}/var/nix/jigd/socket"`
        local flags = lists.concat(w "-std=c++26 -O2 -Wall -Wextra -Werror -UNDEBUG", { socket })
        if b.tests_run then
          b.run { "c++ ? broker.cc jsem_test.cc -o jsem_test", flags }
          b.run "./jsem_test"
        end
        b.run { "c++ ? broker.cc main.cc -o ?/jsem", flags, (b.out / "bin"):mkdir() }
      '';
    }
  ];
  tests.version = false;
}
