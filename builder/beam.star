# shared by the BEAM build systems (mix, rebar3)
load("./core.star", "base", "dep_root", "write_launcher")

# a Hex tarball's contents.tar.gz into `dest`
def unpack(tar, dest):
    mkdir(dest)
    sh_out("bsdtar -xOf $tar contents.tar.gz | bsdtar -xzf - -C $dest")

# escript derives the module to call from the file name, so an escript cannot be renamed to
# bin/.<name> behind a launcher: it keeps its name under lib/escript/
def install_escript(c, f):
    name = base(f)
    to = c.out + "/lib/escript/" + name
    mkdir(getenv("out") + "/lib/escript")
    cp(f, to)

    # the target's escript (a dependency), not the one on PATH that ran the build
    write_launcher(c, name, dep_root(c, "erlang", "escripts run under the target erlang") + "/bin/escript", [to])
