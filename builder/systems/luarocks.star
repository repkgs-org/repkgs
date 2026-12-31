load("../core.star", "dep_root", "edit", "project_dir")

# A Lua application or module: `luarocks make` of its rockspec into $out as the one rocks tree,
# dependencies from the set's rock server (fetch.luaRocksSet, locks/luarocks.toml). luarocks'
# bin wrappers start our lua with their tree on package.path. C modules compile with the cc on PATH
# (luarocks takes CC from the environment) against the target lua.
OPTIONS = {
    "rockspec": {"default": None, "type": "string", "doc": "rockspec file when the source has several (null: luarocks picks)"},
    "flags": {"default": [], "doc": "extra arguments for luarocks make"},
}

def _setup(c):
    pass

def _workdir(c):
    return project_dir(c, "luarocks")

# `luarocks.rockspec` when the project has several, else luarocks finds the one
def _install(c):
    o = c.options.luarocks
    lua = dep_root(c, "lua", "rocks run on the target lua")

    # luarocks picks link flags for the os it runs on
    libflag = ["LIBFLAG=-bundle -undefined dynamic_lookup"] if c.platform.os == "macos" else []
    rockspec = [o.rockspec] if o.rockspec != None else []
    sh(
        'luarocks make --tree $tree --only-server=$server --deps-mode one --no-doc LUA_DIR=$lua "CFLAGS=-O2 -fPIC" $libflag $flags $rockspec',
        tree = c.out,
        server = o.deps,
        flags = o.flags,
    )

    # the bin wrappers name luarocks' own config dir (a build tool, nothing reads it at run time)
    # and the tree by absolute path: the tree is where the wrapper is
    def relocate(text):
        m = re_find("LUAROCKS_SYSCONFDIR='[^']*' ", text)
        if m:
            text = text.replace(m[0], "", 1)
        text = text.replace("\nexec ", "\ntree=$(cd \"${0%/*}/..\" && pwd)\nexec ", 1)
        return text.replace(c.out, "'\"$tree\"'")

    for f in glob(c.out + "/bin/*"):
        edit(f, relocate)

luarocks = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    install = _install,
)
