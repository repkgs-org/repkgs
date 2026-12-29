# locks/hackage.toml is the set's one Haskell version set (a rolling snapshot of our own):
#   <pkg> = { version, src, rev, cabal }
# `src` the sha256 of hackage's <pkg>-<version>.tar.gz (hackage publishes none, prefetched),
# `rev`/`cabal` the newest .cabal revision and its sha256 (hackage's JSON). fetch.hackageSet lays
# the whole table out as one file+noindex repository every cabal package solves against offline.
#
# Locking a package = `cabal freeze` of its source with the tree's ghc-bootstrap/cabal-bootstrap,
# the current set as solver preferences so packages agree on versions where they can. Entries that
# still come out different move (printed, verify the other Haskell packages then). GHC's boot
# packages appear in freeze output too and 404 on hackage: skipped.
load("@host", "http_get")
load("./http.star", "cache_dir")
load("./pipeline.star", "root", "tail")

_HACKAGE = "https://hackage.haskell.org/package"

def _tool(attr, bin):
    return sh_out("nix-build $root -A $attr --no-out-link", root = root()) + "/bin/" + bin

# {name: version} that cabal's solver picks for the project at `src`/`sub` with the package's cabal
# options `o`, preferring `old`. The whole source is copied, cabal.project may name siblings
def _solve(src, sub, o, old):
    ghc = _tool("ghc-bootstrap", "ghc")
    cabal = _tool("cabal-bootstrap", "cabal")
    home = cache_dir() + "/uptrack/cabal"
    top = mktemp("-d")
    cp("-r", "--no-preserve=mode", src + "/.", top)
    work = top + "/" + sub
    project = work + "/cabal.project"
    prefs = ", ".join(["%s ==%s" % (n, e["version"]) for n, e in old.items()])
    base = read(project) if exists(project) else "packages: ."
    write(project, "%s\n%s\npreferences: %s\n" % (base, o.get("project", ""), prefs))
    if not glob(home + "/packages/*/01-index.tar"):
        r = sh_result("CABAL_DIR=$home $cabal update")
        if r.code:
            fail("cabal update: " + tail(r.err, 3))
    r = sh_result(
        "CABAL_DIR=$home $cabal freeze --project-dir=$work -w $ghc --disable-tests --disable-benchmarks $flags",
        flags = o.get("flags", []),
    )
    freeze = "" if r.code else read(work + "/cabal.project.freeze")
    rm("-rf", top)
    if r.code:
        fail("cabal freeze: " + tail(r.err, 8))
    out = {}
    for _, name, version in re_find_all("any\\.([A-Za-z0-9-]+) ==([0-9.]+)", freeze):
        out.setdefault(name, version)
    return out

def _prefetch(url):
    return from_json(sh_out("nix store prefetch-file --json --hash-type sha256 $url"))["hash"]

# the entries of the set the package at `src` needs
def lock(src, sub, o, old):
    def one(item):
        name, version = item
        prev = old.get(name)
        if prev and prev["version"] == version:
            return name, prev
        id = name + "-" + version
        r = http_get("%s/%s/revisions/" % (_HACKAGE, id), {"Accept": "application/json"})
        if r.status != 200:
            return None
        last = from_json(r.body)[-1]
        log("  %s r%d%s" % (id, last["number"], " (was %s)" % prev["version"] if prev else ""))
        return name, {
            "version": version,
            "src": _prefetch("%s/%s/%s.tar.gz" % (_HACKAGE, id, id)),
            "rev": str(last["number"]),
            "cabal": sh_out("nix hash convert --hash-algo sha256 --to sri $hash", hash = last["sha256"]),
        }

    return dict(sorted([e for e in par(one, _solve(src, sub, o, old).items(), 8) if e]))
