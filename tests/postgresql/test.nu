# bin/initdb is a symlink to the launcher, in another package. PostgreSQL finds bin/postgres, share/
# and lib/ from the path of the running program, so it must not follow that symlink
# (launcher-exec-path.patch). initdb and postgres refuse uid 0, hence the user namespace
use checks.nu *

let bin = $"($env.pkg)/bin"
let bindir = (^env -i $"($bin)/pg_config" --bindir | str trim)
assert $"pg_config names its own bin: ($bindir)" (($bindir | path expand) == ($bin | path expand))

cd $env.NIX_BUILD_TOP
let user = [$"($env.util)/bin/unshare" --user --map-user=1000 --map-group=1000]

# through a link in a different directory too, as in a profile
^ln -s $"($bin)/initdb" initdb-link
let init = (^env -i LC_ALL=C ...$user $"($env.NIX_BUILD_TOP)/initdb-link" -D data -U t --no-sync | complete)
assert $"initdb makes a database: ($init.stdout)($init.stderr)" ($init.exit_code == 0)

let query = ("select 'answer ' || 6 * 7;\n" | ^env -i LC_ALL=C ...$user $"($bin)/postgres" --single -D data postgres | complete)
assert $"the server answers: ($query.stdout)($query.stderr)" ($query.exit_code == 0 and ($query.stdout | str contains "answer 42"))
done
