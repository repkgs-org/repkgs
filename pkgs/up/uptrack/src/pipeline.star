# discover → resolve → decide → apply → verify (docs/uptrack.md). Each stage takes and returns
# package records (dicts); only `resolve` talks to upstreams, only `apply` writes files.
load("@host", "format_time", "now", "parse_time")
load("./datasource.star", "versions")
load("./purl.star", "purl_parse")
load("./version.star", "satisfies", "version_cmp", "version_max")
load("../../../../builder/sys-libs.star", "wanted")

_UNPACK = beside("unpack.star")

# the keys a sources.toml may carry, per table
_KNOWN = {
    "top": ["upstream", "source", "pin", "watch", "locks"],
    "upstream": ["purl", "allow", "prerelease", "every", "group", "cpe", "frozen", "relocks"],
    "watch": ["url", "regex", "purl"],
    "source": ["key", "url", "hash", "unpack", "name", "frozen"],
    "locks": ["go", "hackage", "luarocks"],
}

# stages an update.star beside sources.toml may replace
_HOOKS = ["resolve", "files", "verify"]

# the package tree: $UPTRACK_ROOT, default the working directory. Without symlinks and a / at the end:
# glob does not walk into a symlink, and others cut this off the paths of the packages
def root():
    return realpath(getenv("UPTRACK_ROOT", None) or getenv("PWD"))

def _name(path):
    return path.split("/")[-1]

def tail(text, n):
    return "\n".join(text.splitlines()[-n:])

# why an attempt failed, without the name of the function
def reason(r):
    return r.error.removeprefix("fail: ")

# d without the keys `names`
def without(d, *names):
    return {k: v for k, v in d.items() if k not in names}

def _check_keys(file, table, record):
    bad = [k for k in record if k not in _KNOWN[table]]
    if bad:
        fail("%s: unknown %s keys %s. Known: %s" % (file, table, ", ".join(bad), " ".join(_KNOWN[table])))

# what a hook has for others: names with a _ at the start are its own
def _exports(module):
    return [n for n in dir(module) if not n.startswith("_")]

def _package(file, load_hook):
    t = {"upstream": {}, "source": [], "pin": {}, "watch": {}, "locks": {}} | from_toml(read(file))
    _check_keys(file, "top", t)
    for table in ("upstream", "watch", "locks"):
        _check_keys(file, table, t[table])

    # in-tree sources (source = ./src) have nothing to track but may still lock dependencies.
    # `frozen = "<reason>"` pins a dead upstream: nothing to poll, hash stays as written
    tracked = "purl" in t["upstream"]
    if not tracked and "frozen" not in t["upstream"] and (t["source"] or not t["locks"]):
        fail(file + ": upstream.purl (or frozen) is required")
    for s in t["source"]:
        _check_keys(file, "source", s)

        # a bump would keep fetching the old file under the new version. `frozen = "<reason>"` on
        # the source: a file that does not follow the pin (a distro's build for one cpu)
        if tracked and "frozen" not in s and "{" not in s["url"]:
            fail("%s: source %s url has no {placeholder} (frozen = \"reason\" if it is not meant to follow the version)" % (file, s["key"]))
    folder = file.removesuffix("/sources.toml")
    hook = folder + "/update.star" if exists(folder + "/update.star") else None
    hooks = _exports(load_hook(hook)) if hook else []
    bad = [n for n in hooks if n not in _HOOKS]
    if bad:
        fail("%s: unknown exports %s. Known: %s" % (hook, ", ".join(bad), " ".join(_HOOKS)))
    return t | {"name": _name(folder), "dir": folder, "file": file, "tracked": tracked, "hook": hook, "hooks": hooks}

# every sources.toml under `folder`, validated, as package records. load_hook(path) gives the module
# of an update.star: only main.star may load a path that it computes
def discover(folder, load_hook):
    return [_package(f, load_hook) for f in glob(folder + "/**/sources.toml")]

def _has_hook(pkg, stage):
    return stage in pkg["hooks"]

# what to ask upstream for: [watch] if set, else the purl
def _watch_purl(pkg):
    watch = pkg["watch"]
    if "purl" not in watch and "url" in watch:
        return {"type": "generic", "namespace": "", "name": pkg["name"], "qualifiers": watch}
    return purl_parse(watch.get("purl", pkg["upstream"].get("purl")))

# Adds `candidates` [{version date prerelease tag? url? sha256?}] and `error` per package
def resolve(pkgs, load_hook):
    hooks = {p["hook"]: load_hook(p["hook"]) for p in pkgs if _has_hook(p, "resolve")}

    def one(pkg):
        got = attempt(lambda: hooks[pkg["hook"]].resolve(pkg) if _has_hook(pkg, "resolve") else versions(_watch_purl(pkg)))
        return pkg | {"candidates": got.value if got.ok else [], "error": None if got.ok else reason(got)}

    return par(one, pkgs, 8)

_UNITS = {"min": 60, "h": 3600, "hr": 3600, "d": 86400, "day": 86400, "w": 604800, "wk": 604800}

def _seconds(text):
    m = re_find("^([0-9]+) *([a-z]+)$", text.strip())
    if not m or m[2] not in _UNITS:
        fail("every: %s is no time such as 30day" % text)
    return int(m[1]) * _UNITS[m[2]]

# the day of a date in the zone that it names
def _day(date):
    day = re_find("^[0-9]{4}-[0-9]{2}-[0-9]{2}", date)
    return day[0] if day else format_time(parse_time(date))[:10]

# The newest releases on the release line of `current` that `best` hides: the newest with the same
# major.minor and the newest with the same major. A security release often comes only there while
# `best` is a new major version
def _on_line(current, best, versions):
    part = lambda v, n: re_sub("^[vV]([0-9])", "${1}", v).split(".")[:n]
    lines = [
        version_max([v for v in versions if part(v, n) == part(current, n) and version_cmp(v, current) > 0])
        for n in (2, 1)
        if part(best, n) != part(current, n)
    ]
    return list({v: None for v in lines if v})

# Adds `from`, `to` (None: nothing to do), `note` (why, or why not) and, when there is an update,
# `line` (newer releases on the pinned line, when `to` leaves it), `pin` (the [pin] table to write)
# and the expanded `sources` [{key url unpack}]. Pure.
def _decide(pkg, prerelease):
    u = pkg["upstream"]
    current = pkg["pin"].get("version")
    allowed = [
        v
        for v in pkg["candidates"]
        if (prerelease or u.get("prerelease") or not v.get("prerelease")) and satisfies(v["version"], u.get("allow"))
    ]

    # `every`: ignore releases younger than the interval
    young = []
    if "every" in u:
        young = [v for v in allowed if v.get("date") and now() - parse_time(v["date"]) < _seconds(u["every"])]
    eligible = [v for v in allowed if v not in young]
    best = version_max([v["version"] for v in eligible])
    entry = pkg | {"from": current, "to": None, "note": None}
    problem = pkg["error"]
    if problem == None and not pkg["candidates"]:
        problem = "datasource returned no versions"
    if problem == None and best == None:
        problem = "all %d candidates filtered by allow/prerelease/every" % len(pkg["candidates"])
    if problem != None:
        return entry | {"note": problem}
    if current != None and version_cmp(best, current) <= 0:
        return entry
    new = [v for v in eligible if v["version"] == best][0]
    day = _day(new["date"]) if new.get("date") else None
    newer_pre = version_max([v["version"] for v in pkg["candidates"] if v.get("prerelease") and version_cmp(v["version"], best) > 0])
    line = _on_line(current, best, [v["version"] for v in eligible]) if current != None else []
    note = []
    if line:
        note.append("also on the line of %s: %s" % (current, " ".join(line)))
    if day:
        note.append("released " + day)
    if young:
        note.append("%d newer held by every=%s" % (len(young), u["every"]))
    if newer_pre:
        note.append("pre-release %s ignored" % newer_pre)

    # [pin] = the candidate minus datasource bookkeeping. Whatever else a resolve hook put there
    # (jdk-bootstrap's file name spelling) is kept and usable as {key} in urls
    pin = without(new | {"date": day}, "prerelease", "url", "sha256")
    pin = {k: v for k, v in pin.items() if v != None}
    sources = [{"key": s["key"], "url": expand(s["url"], pin), "unpack": s.get("unpack", True)} for s in pkg["source"]]
    return entry | {"to": best, "line": line, "note": ", ".join(note), "candidate": new, "pin": pin, "sources": sources}

def decide(pkgs, prerelease = False):
    return [_decide(p, prerelease) for p in pkgs]

# url templates: every [pin] key as {key}, plus {version_} (dots as underscores) {major} {minor},
# and {tag} falling back to the version
def expand(template, pin):
    parts = pin["version"].split(".")
    keys = {"tag": pin["version"], "version_": "_".join(parts), "major": parts[0], "minor": parts[1] if len(parts) > 1 else "0"}
    for k, v in (keys | without(pin, "sys")).items():
        template = template.replace("{%s}" % k, str(v))
    return template

# the hash nix/sources.nix expects: the NAR hash of the unpacked tree (unpack.star, shared with the
# fetcher), or the file's own for `unpack = false`. `sys`: the libraries of ours the tree's lock
# files can link (builder/sys-libs.star), for [pin]
def _prefetch(url, unpack):
    f = from_json(sh_out("nix store prefetch-file --json $url"))
    if not unpack:
        return {"hash": f["hash"], "sys": []}
    tmp = mktemp("-d")
    tree = tmp + "/src"
    sh_out("$rig $_UNPACK $archive $tree", rig = rig_exe(), archive = f["storePath"])
    r = {"hash": sh_out("nix hash path --sri --type sha256 $tree"), "sys": wanted(tree)}
    rm("-rf", tmp)
    return r

# pin with `sys`, and without the key when there is nothing to link
def _with_sys(pin, sys):
    return without(pin, "sys") | ({"sys": sys} if sys else {})

# sources.toml with `hash` filled in for every [[source]] and [pin] set to `pin` plus `sys`.
# `known`: key -> hash already at hand (an upstream-published sha256), not prefetched again
def _with_hashes(t, pin, known = {}):
    source = []
    found = []
    for s in t["source"]:
        url = expand(s["url"], pin)
        log("  " + url)

        # a frozen source keeps its hash, a known one needs no download
        hash = s.get("hash") if "frozen" in s else known.get(s["key"])
        got = {"hash": hash, "sys": []} if hash else _prefetch(url, s.get("unpack", True))
        source.append(s | {"hash": got["hash"]})
        found += got["sys"]

    # [locks] hackage: no lock file in the tree, sys is the lock step's (set_sys) and kept here
    sys = t.get("pin", {}).get("sys", []) if "hackage" in t.get("locks", {}) else sorted(set(found))
    if sys:
        log("  sys: " + " ".join(sys))
    return t | {"source": source, "pin": _with_sys(pin, sys)}

# sources.toml with the comments of before, as treefmt (taplo) formats it, so an update commits clean
def _save_toml(file, t):
    write(file, to_toml(t, like = read(file)))
    if which("taplo"):
        r = sh_result("taplo format $file")
        if r.code:
            fail("taplo format %s: %s" % (file, r.err.strip()))

# [pin] sys = `sys` for ecosystems whose lock lives outside the source (locks.star add)
def set_sys(pkg, sys):
    t = from_toml(read(pkg["file"]))
    pin = t.get("pin", {})
    if pin.get("sys", []) == sys:
        return
    log("  sys: " + " ".join(sys))
    _save_toml(pkg["file"], t | {"pin": _with_sys(pin, sys)})

# re-prefetch every source at the current pin (after editing a url, or for sys), no version change
def rehash(pkg):
    t = from_toml(read(pkg["file"]))
    if "version" not in t.get("pin", {}):
        fail(pkg["file"] + ": no [pin] version to rehash at")
    _save_toml(pkg["file"], _with_hashes(t, t["pin"]))

# write hashes + [pin] for the decided update into sources.toml, then the `files` hook's outputs
def apply(entry, load_hook):
    new = entry["candidate"]
    known = {}
    for s in entry["sources"]:
        # a registry-published sha256 is the flat file's: usable only where we keep the file as is
        if not s["unpack"] and s["url"] == new.get("url") and new.get("sha256"):
            known[s["key"]] = sh_out("nix hash convert --hash-algo sha256 --to sri $hash", hash = new["sha256"])
    _save_toml(entry["file"], _with_hashes(from_toml(read(entry["file"])), entry["pin"], known))
    if _has_hook(entry, "files"):
        for path, content in load_hook(entry["hook"]).files(entry).items():
            write(entry["dir"] + "/" + path, content)
            log("  wrote " + path)

# nix-build the package (or run its verify hook): adds verified, took (seconds), and out/closure
# (bytes) or log
def verify(pkg, load_hook):
    if _has_hook(pkg, "verify"):
        return pkg | load_hook(pkg["hook"]).verify(pkg)
    start = now()
    r = sh_result("nix-build $root -A $name --no-out-link", root = root(), name = pkg["name"])
    took = now() - start
    if r.code:
        return pkg | {"verified": False, "took": took, "log": tail(r.err, 40)}
    out = r.out.splitlines()[-1]
    info = from_json(sh_out("nix path-info -S --json $out"))
    closure = (info.values() if type(info) == "dict" else info)[0]["closureSize"]
    return pkg | {"verified": True, "took": took, "out": out, "closure": closure}
