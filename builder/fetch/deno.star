# Producer for fetch.denoDeps { source, root? }, first stage. deno.lock (version 4 or 5) pins
#   npm    "<name>@<version>[_peers]" -> sha512 SRI of the registry tarball
#   jsr    "@scope/name@<version>"    -> sha256 of jsr.io/@scope/name/<version>_meta.json, whose
#                                        `manifest` then pins every file of the package
#   remote "https://…"                 -> sha256 of that module
# This stage fetches tarballs, _meta.json files and https: modules; deno-files.star runs once
# they exist, fetches the jsr modules the manifests list and lays out the DENO_DIR.
load("./dyn-drv.star", "fetchurls", "lock_path", "stage", "uniq_by")
load("./npm-registry.star", "flat_name", "split_id", "tarball_url")

JSR = "https://jsr.io"

# "vite@5.0.0_@types+node@20.0.0": the peer suffix starts at the first "_" after the version
def npm_key_id(key):
    return split_id(re_sub("^(@?[^@]+@[^_]*)_.*", "${1}", key))

def pick(rows, **fields):
    return [{to: r[field] for to, field in fields.items()} for r in rows]

def main():
    lock = from_json(read(lock_path("deno.lock")))
    if int(lock.get("version", "3")) < 4:
        fail("denoDeps: deno.lock older than version 4, regenerate it with deno >= 2")

    npm = []
    for key, entry in lock.get("npm", {}).items():
        name, version = npm_key_id(key)
        npm.append(dict(
            name = name,
            version = version,
            url = tarball_url(name, version),
            integrity = entry["integrity"],
            file = "%s-%s.tgz" % (flat_name(name), version),
        ))
    npm = fetchurls(uniq_by(npm, "url"))  # one for each name and version

    jsr = []
    for key, entry in lock.get("jsr", {}).items():
        name, version = split_id(key)
        jsr.append(dict(
            name = name,
            version = version,
            url = "%s/%s/%s_meta.json" % (JSR, name, version),
            file = "jsr-%s-%s_meta.json" % (flat_name(name), version),
            sha256 = entry["integrity"],
        ))
    jsr = fetchurls(jsr)

    https = fetchurls([
        dict(url = url, file = re_sub("^[a-z]+://|[?#].*", "", url), sha256 = sha256)
        for url, sha256 in lock.get("remote", {}).items()
    ])

    log("denoDeps: %d npm, %d jsr, %d https" % (len(npm), len(jsr), len(https)))
    stage(
        "deno-deps",
        "deno-files.star",
        dict(
            npm = pick(npm, name = "name", version = "version", url = "url", integrity = "integrity", tarball = "out", drv = "drv"),
            jsr = pick(jsr, name = "name", version = "version", url = "url", meta = "out", drv = "drv"),
            https = pick(https, url = "url", src = "out", drv = "drv"),
        ),
        [r["drv"] for r in npm + jsr + https],
    )
