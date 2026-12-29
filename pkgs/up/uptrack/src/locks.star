load("./lock-go.star", lock_go = "lock")
load("./lock-hackage.star", lock_hackage = "lock")
load("./lock-luarocks.star", lock_luarocks = "lock")
load("./pipeline.star", "root", "set_sys", "tail")

# The repo-wide locks/<eco>.toml (file format, and filling it from packages' [locks]): `[<eco>]` then one `"<key>" = { ... }` line per entry, sorted.
# Line-oriented so concurrent additions merge textually (.gitattributes: merge=union); `_write`
# is the normal form, `_normalize` repairs what a union merge leaves (order, duplicate lines).
load("../../../../builder/sys-libs.star", "wanted_for")

# $UPTRACK_LOCKS, default <root>/locks
def _dir():
    return getenv("UPTRACK_LOCKS", None) or root() + "/locks"

# entries of <eco>.toml, {} when absent
def _read(eco):
    f = "%s/%s.toml" % (_dir(), eco)
    return from_toml(read(f))[eco] if exists(f) else {}

def _render(eco, entries):
    lines = ["[%s]" % eco]
    for k, v in sorted(entries.items()):
        lines.append("\"%s\" = { %s }" % (k, ", ".join(["%s = \"%s\"" % x for x in sorted(v.items())])))
    return "\n".join(lines) + "\n"

# replace <eco>.toml with `entries` in normal form
def _write(eco, entries):
    mkdir(_dir())
    write("%s/%s.toml" % (_dir(), eco), _render(eco, entries))

# rewrite a locks file in normal form. Duplicate lines from a union merge are dropped before
# parsing (TOML rejects duplicate keys); differing values for one key stay an error
def _normalize(file):
    eco = file.split("/")[-1].removesuffix(".toml")
    raw = read(file)
    got = attempt(from_toml, raw)
    entries = got.value if got.ok else from_toml("\n".join(list({l: None for l in raw.splitlines()})))
    norm = _render(eco, entries[eco])
    if norm != raw:
        write(file, norm)

# the source of a package at the current pin. Fetched sources are derivations (nix-build), in-tree
# ones (source = ./src) plain paths
def _source(name):
    attr = name + ".src"
    r = sh_result("nix-build $root -A $attr --no-out-link", root = root())
    if not r.code:
        return r.out.strip()
    p = sh_out("nix eval --raw -f $root $attr", root = root())
    if not exists(p):
        fail("%s: %s" % (attr, tail(r.err, 3)))
    return p

# add this package's dependencies ([locks] go = "<dir in source>") to <eco>.toml from the source;
# entries already present are not fetched again. Returns [(eco, keys)]: what this package uses, for prune
def add(pkg):
    if not pkg["locks"]:
        return []
    src = _source(pkg["name"])
    out = []
    for eco, sub in pkg["locks"].items():
        old = _read(eco)
        if eco == "go":
            mine = lock_go(src + "/" + sub, old)
        elif eco == "hackage":
            options = from_json(sh_out("nix eval --json -f $root $attr", root = root(), attr = pkg["name"] + ".spec.cabal"))
            mine = lock_hackage(src, sub, options, old)
        else:
            mine = lock_luarocks(src + "/" + sub, old)
        new = old | mine
        log("  %s: %d entries, %d new" % (eco, len(mine), len(new) - len(old)))
        _write(eco, new)

        # no lock file in the source for prefetch to read: sys comes from the solved names
        if eco == "hackage":
            set_sys(pkg, wanted_for("hackage", list(mine)))
        out.append((eco, list(mine)))
    return out

# rewrite each table to exactly the keys in `used` ({eco: keys}), dropping the rest
def prune(used):
    for eco, keys in used.items():
        old = _read(eco)
        kept = {k: old[k] for k in keys}
        log("%s: kept %d, dropped %d" % (eco, len(kept), len(old) - len(kept)))
        _write(eco, kept)

# treefmt entry point: locks/<eco>.toml to normalize in place
def main():
    for f in args:
        _normalize(f)
