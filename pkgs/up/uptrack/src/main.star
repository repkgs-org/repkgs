# uptrack: upstream tracking for package trees. docs/uptrack.md
# `uptrack` beside this starts it with this folder in --path, so that a hook of any tree can
# load("http.star", …), datasource.star, purl.star and version.star.
load("./describe.star", "changed", "rebuilds", "render")
load("./locks.star", "add", "prune")
load("./pipeline.star", "decide", "discover", "reason", "resolve", "root", pipeline_apply = "apply", pipeline_rehash = "rehash", pipeline_verify = "verify")
load("./purl.star", "purl_parse")

# rig lets only the file that it starts load a path that a script computes
def _load_hook(path):
    return load_module(path)

# `everything` also yields packages with nothing to poll (in-tree source, frozen upstream)
def _selected(names, everything = False):
    pkgs = [p for p in discover(root(), _load_hook) if everything or p["tracked"]]
    have = [p["name"] for p in pkgs]
    missing = [n for n in names if n not in have]
    if missing:
        fail("no sources.toml for " + ", ".join(missing))
    return [p for p in pkgs if p["name"] in names] if names else pkgs

def _planned(names, prerelease = False):
    return decide(resolve(_selected(names), _load_hook), prerelease)

# columns with two spaces between them, and nothing for no rows
def _table(rows):
    if not rows:
        return ""
    lines = [list(rows[0])] + [["" if v == None else str(v) for v in r.values()] for r in rows]
    width = [max([len(l[i]) for l in lines]) for i in range(len(lines[0]))]
    return "\n".join(["  ".join([t + " " * (width[i] - len(t)) for i, t in enumerate(l)]).rstrip() for l in lines])

def _pick(entry, *keys):
    return {k: entry[k] for k in keys}

def list_(*names):
    """parse and validate every sources.toml

    NAMES: packages, default all"""
    print(_table([
        {"name": p["name"], "purl": p["upstream"]["purl"], "version": p["pin"].get("version"), "hooks": " ".join(p["hooks"])}
        for p in _selected(names)
    ]))

def check(*names, json = False, prerelease = False):
    """resolve and decide, write nothing. Exits 10 when updates are pending

    NAMES: packages, default all
    --json: plan entries instead of tables
    --prerelease: accept pre-releases"""
    plan = _planned(names, prerelease)
    if json:
        print(to_json(plan, indent = 2))
        return 0
    errs = [_pick(e, "name", "from", "note") for e in plan if e["to"] == None and e["note"] != None]
    ups = [_pick(e, "name", "from", "to", "note") for e in plan if e["to"] != None]
    for rows in (errs, ups):
        if rows:
            log(_table(rows))
    log("%d checked, %d pending, %d problems" % (len(plan), len(ups), len(errs)))
    return 10 if ups else 0

# One commit per applied update, nixpkgs style `name: 1.2 -> 1.3`, so a bad bump reverts on its
# own. Only the package directory and locks/ go in, other working-copy changes stay put
def _commit_update(e):
    top = root()
    paths = [p for p in (e["dir"].removeprefix(top + "/"), "locks") if exists(top + "/" + p)]
    body = [s["url"] for s in e["sources"]]
    if "date" in e["pin"]:
        body.append("released " + e["pin"]["date"])
    msg = "\n".join(["%s: %s -> %s" % (e["name"], e["from"] or "", e["to"]), ""] + body) + "\n"
    if exists(top + "/.jj"):
        sh_out("jj commit --quiet -m $msg $paths", cwd = top)
    else:
        sh_out("git add -A -- $paths", cwd = top)
        sh_out("git commit --quiet -m $msg --only -- $paths", cwd = top)

def apply(*names, plan = "", prerelease = False, commit = False):
    """prefetch and write hash + [pin] (+ hook files, locks) for pending updates. `verify` builds them

    NAMES: packages, default all
    --plan FILE: apply a saved `check --json` instead of resolving
    --prerelease: accept pre-releases
    --commit: one commit per update (`name: from -> to`), jj or git"""
    entries = from_json(read(plan)) if plan else _planned(names, prerelease)
    done = []
    for e in entries:
        if e["to"] == None:
            continue
        log("%s: %s → %s" % (e["name"], e["from"] or "", e["to"]))
        pipeline_apply(e, _load_hook)
        add(e)

        # a solver input changed (the compiler a version set was solved for): redo every lock of that ecosystem
        for eco in e["upstream"].get("relocks", []):
            for p in _selected([], everything = True):
                if p["locks"].get(eco):
                    log("  relock " + p["name"])
                    add(p)
        if commit:
            _commit_update(e)
        done.append(_pick(e, "name", "from", "to"))
    print(_table(done))

def describe(*names, base = "origin/main", group = "batch", no_rebuilds = False):
    """pull request title and text for the updates in the working tree since `base`

    README.md "Pull requests": the title on the first line, then the text. Risk stays for the author
    NAMES: packages, default all that differ from base
    --base REV: revision to compare with
    --group NAME: name of the batch, for more than one package
    --no-rebuilds: do not count the changed derivations (two evaluations of nix/checks.nix)"""
    pkgs = changed(_selected(names), base)
    if not pkgs:
        fail("no [pin] version differs from " + base)
    title, body = render(pkgs, None if no_rebuilds else rebuilds(base), group)
    print("%s\n\n%s\n" % (title, body))

def verify(*names):
    """build packages at their current pin (after a manual edit, or to re-check)

    NAMES: packages, default all"""
    rows = []
    for p in _selected(names):
        v = pipeline_verify(p, _load_hook)
        took = v.get("took")
        size = v.get("closure")
        rows.append({
            "name": p["name"],
            "verified": to_json(v["verified"]),
            "took": "%d s" % took if took != None else None,
            "closure": "%d.%d MB" % (size // 1000000, size // 100000 % 10) if size != None else None,
        })
    print(_table(rows))

def rehash(*names):
    """re-prefetch sources at the current pin, e.g. after editing a url

    NAMES: packages, default all"""
    for p in _selected(names, everything = True):
        log(p["name"])
        r = attempt(pipeline_rehash, p)
        if not r.ok:
            log("  failed: " + reason(r))

def lock(*names, prune_ = False):
    """record dependency hashes in locks/<eco>.toml for packages with [locks], at their current pin

    NAMES: packages, default all with [locks]
    --prune: afterwards drop entries no package uses any more (looks at every package, ignores names)"""
    used = {}
    for p in _selected([] if prune_ else names, everything = True):
        if p["locks"]:
            log(p["name"])
            for eco, keys in add(p):
                used[eco] = used.get(eco, {}) | {k: None for k in keys}
    if prune_:
        prune({eco: list(keys) for eco, keys in used.items()})

def init(dir, purl, url, *, allow = ""):
    """write a new sources.toml and pin it to the newest version upstream lists

    DIR: package directory
    PURL: pkg:github/owner/repo, pkg:pypi/name, pkg:gnu/name, pkg:generic/name?url=…
    URL: source template with {version} {version_} {major} {minor} {tag}
    --allow RANGE: version range to stay in, e.g. ==3.12.*"""
    purl_parse(purl)
    f = dir + "/sources.toml"
    if exists(f):
        fail(f + " exists")
    mkdir(dir)
    upstream = {"purl": purl} | ({"allow": allow} if allow else {})
    write(f, to_toml({"upstream": upstream, "source": [{"key": "default", "url": url}]}))
    e = _planned([realpath(dir).split("/")[-1]])[0]
    if e["to"] == None:
        rm("-f", f)
        fail("%s: %s" % (purl, e["note"]))
    pipeline_apply(e, _load_hook)
    log("%s: %s" % (f, e["to"]))

def main():
    cli(
        {
            "list": list_,
            "check": check,
            "apply": apply,
            "verify": verify,
            "describe": describe,
            "rehash": rehash,
            "lock": lock,
            "init": init,
        },
        doc = "uptrack: upstream tracking for package trees (docs/uptrack.md)",
    )
