# bin/initdb is a symlink to the launcher, in another package. PostgreSQL finds bin/postgres, share/
# and lib/ from the path of the running program, so it must not follow that symlink
# (launcher-exec-path.patch). initdb and postgres refuse uid 0, hence the user namespace
load("checks.star", "done", "expect")

def main():
    bin = getenv("pkg") + "/bin"
    bindir = sh_out("env -i $bin/pg_config --bindir")
    expect("pg_config names its own bin: " + bindir, realpath(bindir) == realpath(bin))

    top = getenv("NIX_BUILD_TOP")
    cd(top)
    user = [getenv("util") + "/bin/unshare", "--user", "--map-user=1000", "--map-group=1000"]

    # through a link in a different directory too, as in a profile
    sh("ln -s $bin/initdb initdb-link")
    r = sh_result("env -i LC_ALL=C $user $top/initdb-link -D data -U t --no-sync")
    expect("initdb makes a database: " + r.out + r.err, r.code == 0)

    r = sh_result("""echo "select 'answer ' || 6 * 7;" | env -i LC_ALL=C $user $bin/postgres --single -D data postgres""")
    expect("the server answers: " + r.out + r.err, r.code == 0 and "answer 42" in r.out)
    done()
