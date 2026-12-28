# A cache in jigd for configure results (autoconf's config.cache, cmake's INTERNAL entries) and
# the cache directories of zig, hadrian, mix and rebar3. Entries are keyed on their inputs
# (scripts, flags, dependencies), not on the derivation, so editing a recipe without touching
# those still reuses them.
load("./core.star", "note")

# `files`: the scripts whose results are cached. `args`: their command line, when results depend
# on it (autoconf rejects a config.cache made under other CFLAGS=..). Always in the key: the store
# paths the build sees (toolchain and dependencies, which results mention by path), the cc flags
# jig injects, and $out unless with_out = False (configure records the prefix)
def key(c, kind, files, args = [], with_out = True):
    id = dict(
        files = [sha256(read(f)) for f in sorted(files)],
        args = args,
        roots = c.roots,
        cc = from_json(getenv("PKGS_CC")).values(),
        out = c.out if with_out else None,
    )
    return "build1/%s/%s" % (kind, sha256(to_json(id)))

# one file back from jigd. False: nothing there (or no daemon: builds work without)
def restore(c, key, file):
    return c.cache and sh_ok("jig cache get $key $file")

# best effort: a daemon gone is no error
def store(c, key, file):
    if c.cache and exists(file) and not sh_ok("jig cache put $key $file"):
        note("build-cache", "put %s failed" % key)

# a directory tree: file contents deduplicated in jigd, one listing per key
def restore_dir(c, key, dir):
    return c.cache and sh_ok("jig cache get-dir $key $dir")

def store_dir(c, key, dir):
    if c.cache and exists(dir):
        sh_out("jig cache put-dir $key $dir")
