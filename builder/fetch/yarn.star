# Producer for fetch.yarnDeps { source, root? }: yarn.lock v1 (classic) gives every registry entry
# `resolved "<tarball url>#<sha1>"` and (yarn >= 1.10) `integrity <SRI>`, so each becomes a
# builtin:fetchurl fixed by that hash. Output is a yarn offline mirror: a flat directory of
# tarballs named the way `yarn install --offline` looks them up (the URL's basename, prefixed
# `@scope-` for scoped packages). yarn re-verifies each against the lock.
load("./dyn-drv.star", "collect", "fetchurls", "lines", "lock_path", "uniq_by", "url_path")

# yarn.lock v1 -> [{keys, resolved, integrity}]. The format is yarn's own: unindented
# `"a@^1", b@2:` headers, two-space indented `field value` lines, values optionally quoted
def parse_lock(text):
    if "__metadata:" in text:
        fail("yarnDeps: yarn.lock is yarn berry (v2+), only yarn classic v1 is supported")
    entries = []
    for line in lines(text):
        if not line or line.startswith("#"):
            continue
        if not line.startswith(" "):
            entries.append(dict(keys = line.rstrip(":"), resolved = None, integrity = None))
            continue
        field = re_find('^(\\S+) "?([^"]*)"?$', line.strip())
        if field and entries and field[1] in ("resolved", "integrity"):
            entries[-1][field[1]] = field[2]
    return entries

# the offline-mirror file name yarn derives from a tarball URL
def mirror_name(url):
    path = url_path(url)
    base = path.split("/")[-1]
    scope = re_find("^/(@[^/]+)/", path)
    return scope[1] + "-" + base if scope else base

def main():
    # workspace / link: / file: entries have no `resolved`
    remote = [e for e in parse_lock(read(lock_path("yarn.lock"))) if e["resolved"] != None]
    foreign = [
        e["keys"]
        for e in remote
        if not re_find("^https?://", e["resolved"]) or re_find("\\.git(#|$)|/tarball/|codeload\\.github\\.com", e["resolved"])
    ]
    if foreign:
        fail("yarnDeps: unsupported `resolved` (git/github/file) for:", ", ".join(foreign))
    unhashed = [e["keys"] for e in remote if e["integrity"] == None]
    if unhashed:
        fail(
            "yarnDeps: no `integrity` (yarn < 1.10 lock, run `yarn install` once with a current yarn 1.x) for:",
            ", ".join(unhashed),
        )
    rows = []
    for e in remote:
        url = e["resolved"].split("#")[0]
        rows.append(dict(url = url, integrity = e["integrity"], file = mirror_name(url)))

    # the same name-version from two registry hosts is one mirror file
    fetched = fetchurls(uniq_by(rows, "file"))
    collect("yarn-deps", [dict(link = f["out"], to = f["file"]) for f in fetched], [f["drv"] for f in fetched])
