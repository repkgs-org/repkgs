# purl type → candidates {version date prerelease tag? url? sha256?}; each source fills what it
# knows, `versions` completes date/prerelease. All GETs go through http.star's cache.
load("./http.star", "HOUR", "MINUTE", "http_cached")
load("./version.star", "from_tag", "is_prerelease")

def _fetch(url, what, max_age = 10 * MINUTE):
    r = http_cached(url, max_age)
    if r.status != 200:
        fail("%s: GET %s → %d" % (what, url, r.status))
    return r.body

def _url_encode(s):
    return "".join([c if c.isalnum() else "%%%X" % ord(c) for c in s.elems()])

# releases if the project publishes any, else tags. ?releases=N asks for more than the newest 20:
# an older series that still gets releases (llvm 21 behind 22 and 23) is not among those. Not the
# default: a long history has tags that are no versions, and some repositories time out at 100
def _github(p):
    repo = "https://api.github.com/repos/%s/%s" % (p["namespace"], p["name"])
    rels = [
        {"version": from_tag(r["tag_name"]), "date": r["published_at"], "prerelease": r["prerelease"], "tag": r["tag_name"]}
        for r in _fetch("%s/releases?per_page=%s" % (repo, p["qualifiers"].get("releases", 20)), repo)
        if not r["draft"]
    ]
    return rels or [{"version": from_tag(t["name"]), "tag": t["name"]} for t in _fetch(repo + "/tags?per_page=100", repo)]

# pkg:gitlab/<ns>/<name>[?repository_url=https://gitlab.example.org]
def _gitlab(p):
    host = p["qualifiers"].get("repository_url", "https://gitlab.com")
    id = _url_encode(p["namespace"] + "/" + p["name"])
    return [
        {"version": from_tag(t["name"]), "date": (t.get("commit") or {}).get("created_at"), "tag": t["name"]}
        for t in _fetch("%s/api/v4/projects/%s/repository/tags?per_page=100" % (host, id), p["name"])
    ]

def _pypi(p):
    out = []
    for v, files in _fetch("https://pypi.org/pypi/%s/json" % p["name"], p["name"])["releases"].items():
        files = [f for f in files if not f["yanked"]]
        sdist = ([f for f in files if f["packagetype"] == "sdist"] or [{}])[0]
        if files:
            sha = sdist.get("digests", {}).get("sha256")
            out.append({"version": v, "date": files[0]["upload_time_iso_8601"], "url": sdist.get("url"), "sha256": sha})
    return out

def _crates(p):
    versions = _fetch("https://crates.io/api/v1/crates/%s/versions" % p["name"], p["name"])["versions"]
    return [{"version": v["num"], "date": v["created_at"]} for v in versions if not v["yanked"]]

def _npm(p):
    name = "/".join([n for n in (p["namespace"], p["name"]) if n])
    doc = _fetch("https://registry.npmjs.org/" + name.replace("/", "%2f", 1), name)
    return [{"version": v, "date": doc["time"].get(v)} for v in doc["versions"]]

def _hackage(p):
    doc = _fetch("https://hackage.haskell.org/package/%s/preferred" % p["name"], p["name"])
    return [{"version": v} for v in doc["normal-version"]]

# a directory index or download page: <name>-<version>.tar.* links, date from the same line if any
def _listing(url, name, regex = None):
    pattern = regex or "(?:^|[/\">])" + name + "-([0-9][0-9a-z.]*?)\\.(?:tar\\.(?:xz|lz|bz2|gz|zst)|zip|tgz)"
    body = _fetch(url, name, 6 * HOUR)

    # JSON (ziglang.org index.json, kernel.org releases.json) has no lines: one for each value at its top
    if type(body) == "string":
        lines = body.splitlines()
    else:
        lines = [to_json(v) for v in (body.values() if type(body) == "dict" else body)]
    found = {}
    for l in lines:
        matches = re_find_all(pattern, l)
        date = re_find("[0-9]{4}-[0-9]{2}-[0-9]{2}", l) if matches else None
        for m in matches:
            found.setdefault(m[1], {"version": m[1], "date": date[0] if date else None})
    return found.values()

# pkg:generic/<name>?url=…[&regex=…]
def _generic(p):
    q = p["qualifiers"]
    if not q.get("url"):
        fail("pkg:generic/%s needs ?url=" % p["name"])
    return _listing(q["url"], p["name"], q.get("regex"))

# pkg:visualstudio/<major>: the release channel names the current VisualStudio.vsman. Its URL
# is not derivable from the version, so the path below download/pr/ rides in [pin] as `pr`
def _visualstudio(p):
    doc = _fetch("https://aka.ms/vs/%s/release/channel" % p["name"], "visualstudio channel")
    doc = from_json(doc) if type(doc) == "string" else doc
    m = [i for i in doc["channelItems"] if i["type"] == "Manifest"][0]
    return [{"version": m["version"], "pr": re_find("/download/pr/(.+)/[^/]+$", m["payloads"][0]["url"])[1]}]

# pkg:applesdk/CLTools_macOSNMOS_SDK: every product in the macOS software update catalog that
# ships that package. The version is the Command Line Tools release in its .pkm metadata, `path`
# (the part of the URL after content/downloads/) rides in [pin] since it is not derivable
_SUCATALOG = "https://swscan.apple.com/content/catalogs/others/index-26-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog"

def _applesdk(p):
    catalog = _fetch(_SUCATALOG, "apple sucatalog", 12 * HOUR)
    links = re_find_all("<string>https://swcdn.apple.com/content/downloads/([^<]+)/%s.pkg</string>" % p["name"], catalog)
    out = []
    for path in {m[1]: None for m in links}:
        pkm = _fetch("https://swdist.apple.com/content/downloads/%s/%s.pkm" % (path, p["name"]), p["name"], 12 * HOUR)
        v = re_find("pkg-info[^>]* version=\"([0-9]+\\.[0-9]+)[.0-9]*\"", pkm)
        if v:
            out.append({"version": v[1], "path": path})
    return out

_SOURCES = {
    "github": _github,
    "gitlab": _gitlab,
    "pypi": _pypi,
    "cargo": _crates,
    "npm": _npm,
    "hackage": _hackage,
    "gnu": lambda p: _listing("https://ftp.gnu.org/gnu/%s/" % p["name"], p["name"]),
    "generic": _generic,
    "visualstudio": _visualstudio,
    "applesdk": _applesdk,
}

def _complete(found):
    found = found | {"prerelease": found.get("prerelease") or is_prerelease(found["version"])}
    return found if "date" in found else found | {"date": None}

# all versions the purl's datasource lists
def versions(p):
    if p["type"] not in _SOURCES:
        fail("no datasource for purl type " + p["type"])
    return [
        _complete(v)
        for v in _SOURCES[p["type"]](p)
        # a tag that moves (elixir's v1.21-latest) is no version
        if re_find("^[0-9]", v["version"]) and not re_find("(?i)(?:latest|nightly|snapshot)$", v["version"])
    ]
