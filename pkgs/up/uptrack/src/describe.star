# Pull request title and text (README.md "Pull requests") for the updates in the working tree
# against a base revision. Risk and the changelog findings stay with the author.
load("./pipeline.star", "reason", "root", "tail")
load("./purl.star", "purl_parse")

# tracked packages whose [pin] version differs from `base`, with `old` = the [pin] there
def changed(pkgs, base):
    out = []
    for p in pkgs:
        r = sh_result("git -C $root show $what", root = root(), what = "%s:%s" % (base, p["file"].removeprefix(root() + "/")))
        old = {} if r.code else from_toml(r.out).get("pin", {})
        if old.get("version") != p["pin"].get("version"):
            out.append(p | {"old": old})
    return out

def _drvs(folder):
    r = sh_result("nix-instantiate $file", file = folder + "/nix/checks.nix")
    if r.code:
        fail("nix-instantiate %s/nix/checks.nix: %s" % (folder, tail(r.err, 3)))
    return set(r.out.splitlines())

# (changed, total) derivations of nix/checks.nix that the working tree changes against `base`
def rebuilds(base):
    tmp = mktemp("-d")
    r = sh_result("git -C $root worktree add --detach --quiet $tmp $base", root = root())
    if r.code:
        fail("git worktree add %s: %s" % (base, r.err.strip()))
    old = attempt(_drvs, tmp)

    # clean-up: what was measured above counts, not this
    sh_result("git -C $root worktree remove --force $tmp", root = root())
    if not old.ok:
        fail(reason(old))
    new = _drvs(root())
    return len(new - old.value), len(new)

# the *.patch files that package.nix names, tried on the new source with the builder's flags:
# [(file, state)]. state: applies, upstream (applies only in reverse), fails, unknown (no source)
def _patches(p):
    nix = p["dir"] + "/package.nix"
    used = read(nix) if exists(nix) else ""
    files = [f for f in glob(p["dir"] + "/*.patch") if f.split("/")[-1] in used]
    if not files:
        return []
    r = sh_result("nix-build $root -A $attr --no-out-link", root = root(), attr = p["name"] + ".src")

    def state(f):
        if r.code:
            return "unknown"
        for flags, name in (([], "applies"), (["-R"], "upstream")):
            if sh_ok("patch -p1 -F0 --dry-run -s -f $flags -d $src -i $f", src = r.out.strip()):
                return name
        return "fails"

    return [(f.split("/")[-1], state(f)) for f in files]

def _links(p):
    u = purl_parse(p["upstream"]["purl"])
    v = p["pin"]["version"]
    name = u["name"]
    full = "/".join([n for n in (u["namespace"], name) if n])
    if u["type"] == "github":
        repo = "https://github.com/" + full
        if "tag" not in p["pin"]:
            return [repo + "/releases"]
        out = ["%s/releases/tag/%s" % (repo, p["pin"]["tag"])]
        if "tag" in p["old"]:
            out.append("%s/compare/%s...%s" % (repo, p["old"]["tag"], p["pin"]["tag"]))
        return out
    known = {
        "pypi": "https://pypi.org/project/%s/%s/" % (name, v),
        "cargo": "https://crates.io/crates/%s/%s" % (name, v),
        "npm": "https://www.npmjs.com/package/%s/v/%s" % (full, v),
        "hackage": "https://hackage.haskell.org/package/%s-%s/changelog" % (name, v),
        "gnu": "https://ftp.gnu.org/gnu/%s/" % name,
    }
    link = known.get(u["type"]) or p["watch"].get("url") or u["qualifiers"].get("url")
    return [link] if link else []

# what changed, without the name
def _change(p):
    if "version" not in p["old"]:
        return "new package at " + p["pin"]["version"]
    return "%s -> %s" % (p["old"]["version"], p["pin"]["version"])

_PATCH_STATES = {
    "upstream": "applies only in reverse: upstream contains it, remove it",
    "fails": "does not apply to the new source",
    "unknown": "not checked: the source did not build",
}

def _patch_lines(name, patches):
    of = "`%s`: " % name if name else ""
    ok = len([1 for _, state in patches if state == "applies"])
    lines = ["- [x] %s%d local patch(es) apply to the new source (`patch --dry-run`)" % (of, ok)] if ok else []
    return lines + ["- [ ] %s`%s` %s" % (of, f, _PATCH_STATES[state]) for f, state in patches if state != "applies"]

# (title, body). One package: the update form. More: the batch form, `group` names the batch.
# count: what `rebuilds` gives, or None
def render(pkgs, count, group):
    one = pkgs[0] if len(pkgs) == 1 else None
    if one:
        title = "%s: %s" % (one["name"], _change(one))
        date = one["pin"].get("date")
        head = ["`uptrack apply %s`: %s%s." % (one["name"], _change(one), ", released " + date if date else "")]
    else:
        title = "updates: %s, %d packages" % (group, len(pkgs))
        head = ["%d updates from `uptrack apply`, one commit for each package." % len(pkgs), "", "| Package | From | To | Released |", "| --- | --- | --- | --- |"]
        head += ["| `%s` | %s | %s | %s |" % (p["name"], p["old"].get("version", "-"), p["pin"]["version"], p["pin"].get("date", "")) for p in pkgs]
    body = head + [
        "",
        "## Impact",
        "",
        "- Rebuilds: " + ("%d of %d (`nix/checks.nix`)" % count if count else "not counted"),
        "- Platforms: no change",
        "- Risk: low | medium | high, with one reason",
        "",
        "## Tested",
        "",
    ]
    for p in pkgs:
        body += _patch_lines(None if one else p["name"], _patches(p))
    body += [
        "- [ ] built alone on this base: CI does that",
        "- [ ] upstream changelog read",
        "",
        "## Notes",
        "",
    ]
    body += ["- %s: %s" % ("Upstream" if one else "`%s`" % p["name"], ", ".join(_links(p))) for p in pkgs]
    return title, "\n".join(body)
