# Second stage of fetch.denoDeps (after deno.star; `stage_attrs` names its {npm, jsr, https}).
# Reads the fetched jsr _meta.json files: each module they list becomes a builtin:fetchurl fixed
# by the manifest's sha256, and the collecting derivation lays out what deno reads under $DENO_DIR.
load("./dyn-drv.star", "collect", "fetchurls", "json_file")

JSR = "https://jsr.io"

def main():
    fetched = from_json(read(getenv("stage_attrs")))
    npm, jsr, https = fetched["npm"], fetched["jsr"], fetched["https"]
    modules = []
    for p in jsr:
        modules += jsr_modules(p, from_json(read(p["meta"])))
    modules = fetchurls(modules)
    log("denoDeps: %d jsr modules" % len(modules))

    # remote/<scheme>/<host>[_PORT<n>]/<sha256 of path?query>, each with deno's metadata trailer
    files = [(m["url"], m["content_type"], m["out"]) for m in modules]
    files += [(m["url"], content_type(m["url"]), m["src"]) for m in https]
    files += [(p["url"], "application/json", p["meta"]) for p in jsr]
    layout = [dict(copy = file, append = trailer(url, type), to = cache_path(url)) for url, type, file in files]
    for name, versions in group_by_name(jsr).items():
        url = "%s/%s/meta.json" % (JSR, name)
        listed = to_json(dict(versions = {v["version"]: {} for v in versions}))
        layout.append(dict(write = listed + trailer(url, "application/json"), to = cache_path(url)))

    # npm/registry.npmjs.org/<name>/<version>/ + a registry.json cut to the locked versions ("full" and
    # dist.tarball present: deno asks the registry nothing more)
    for v in npm:
        layout.append(dict(unpack = v["tarball"], to = "npm/registry.npmjs.org/%s/%s" % (v["name"], v["version"])))
    for name, versions in group_by_name(npm).items():
        listed = {
            v["version"]: dict(
                version = v["version"],
                dependencies = {},
                dist = dict(tarball = v["url"], integrity = v["integrity"]),
            )
            for v in versions
        }
        layout.append(json_file(
            "npm/registry.npmjs.org/%s/registry.json" % name,
            {"name": name, "dist-tags": {}, "_deno.packumentFormat": "full", "versions": listed},
        ))

    # the first stage's files are laid out too, so they are inputs of the collecting derivation as well
    collect("deno-deps", layout, [r["drv"] for r in modules + npm + jsr + https])

def group_by_name(rows):
    groups = {}
    for r in rows:
        groups.setdefault(r["name"], []).append(r)
    return groups

# where deno's global cache keeps a URL
def cache_path(url):
    u = re_find("^([a-z]+)://([^/?#:@]+)(?::([0-9]+))?(/[^?#]*)?([?][^#]+)?", url)
    if not u:
        fail("denoDeps: cannot read the URL", url)
    _, scheme, host, port, path, query = u
    return "remote/%s/%s%s/%s" % (scheme, host, "_PORT" + port if port else "", sha256((path or "/") + query))

# what deno appends to a cached body: the response headers it cares about and the URL
def trailer(url, type):
    return "\n// denoCacheMetadata=" + to_json({"headers": {"content-type": type}, "url": url})

# the loadable modules of one jsr package version as `fetchurls` rows. jsr's publish-time module
# graph names them; test data, docs and CI files in the manifest are not fetched
def jsr_modules(p, meta):
    graph = meta.get("moduleGraph2") or meta.get("moduleGraph1") or {}
    rows = []
    for path, file in meta["manifest"].items():
        if path in graph:
            url = "%s/%s/%s%s" % (JSR, p["name"], p["version"], path)
            rows.append(dict(
                url = url,
                content_type = content_type(url),
                file = "jsr-%s-%s%s" % (p["name"], p["version"], path),
                sha256 = file["checksum"].removeprefix("sha256-"),
            ))
    return rows

TYPES = {
    "js": "text/javascript",
    "mjs": "text/javascript",
    "cjs": "text/javascript",
    "jsx": "text/jsx",
    "tsx": "text/tsx",
    "json": "application/json",
    "wasm": "application/wasm",
}

# the lock records no content-type; deno picks the loader by it, so derive it from the extension
def content_type(url):
    file = re_sub("[?#].*", "", url).split("/")[-1]
    stem, _, extension = file.rpartition(".")
    return TYPES.get(extension if stem else "", "text/typescript")
