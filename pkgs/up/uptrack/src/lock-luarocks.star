# locks/luarocks.toml: the set's rock versions, <rock> = { version, sha256 }, `sha256` of
# luarocks.org's <rock>-<version>.src.rock (the manifest publishes none). Locking a package lets
# the tree's luarocks build its rockspec's dependencies from luarocks.org into a scratch tree and
# records what it installed. A rock another package locked at a different version moves (printed).
load("./pipeline.star", "root", "tail")

_LUAROCKS = "https://luarocks.org"

# [(name, version)] luarocks installs for the rockspec under `src`
def _solve(src):
    # luarocks, and the tree's cc for C modules
    built = sh_out("nix-build $root -A luarocks -A toolchain --no-out-link", root = root()).splitlines()
    bins = [b + "/bin" for b in built]
    luarocks = bins[0] + "/luarocks"
    work = mktemp("-d")
    cp("-r", src + "/.", work)
    chmod("-R", "u+w", work)
    r = sh_result(
        """
        PATH=$path $luarocks make (
            --tree $work/.tree --only-deps --deps-mode one --only-server=$_LUAROCKS
        )
        """,
        cwd = work,
        path = ":".join(bins + [getenv("PATH")]),
    )
    if r.code:
        rm("-rf", work)
        fail("luarocks make: " + tail(r.out + r.err, 10))
    rows = sh_out("$luarocks list --tree $work/.tree --porcelain").splitlines()
    rm("-rf", work)
    return [tuple(l.split("\t")[:2]) for l in rows]

# the entries of the set the package at `src` needs: {<rock>: {version sha256}}
def lock(src, old):
    out = {}
    for name, version in _solve(src):
        prev = old.get(name)
        if prev and prev["version"] == version:
            out[name] = prev
            continue
        log("  %s %s%s" % (name, version, " (was %s)" % prev["version"] if prev else ""))
        url = "%s/%s-%s.src.rock" % (_LUAROCKS, name, version)
        hash = from_json(sh_out("nix store prefetch-file --json --hash-type sha256 $url"))["hash"]
        out[name] = {"version": version, "sha256": hash}
    return out
