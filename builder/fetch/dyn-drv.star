# Shared by the dynamic-derivation producers (its siblings in fetch/): they run under builder-rpc-v0 and
# write derivations through `jig nix-store` (worker protocol) instead of fetching anything themselves.

# add a derivation to the store, returns its .drv path
def add_drv(name, drv, refs):
    return sh_out("printf %s $json | jig nix-store add-drv $name.drv $refs", json = to_json(drv))

# "sha512-<base64> sha1-…" (SRI, possibly several) -> the first
def parse_sri(text):
    sri = text.split()[0]
    algo, b64 = sri.split("-", 1)
    return dict(algo = algo, hex = base64_to_hex(b64), sri = sri)

# One builtin:fetchurl derivation per row, made in a single `jig nix-store fetchurls` call. Rows
# carry `file` (store name, sanitised here), `url` and `integrity` (SRI) or `sha256` (hex);
# other fields are kept, `drv` and `out` added.
def fetchurls(rows):
    if not rows:
        return []
    req = []
    for r in rows:
        h = (
            parse_sri(r["integrity"]) if r.get("integrity") else dict(algo = "sha256", hex = r["sha256"].lower(), sri = r["sha256"])
        )
        req.append(
            dict(name = re_sub("^\\.|[^A-Za-z0-9+._?=-]", "_", r["file"]), url = r["url"]) |
            h,
        )
    made = from_json(
        sh_out("printf %s $json | jig nix-store fetchurls", json = to_json(req)),
    )
    return [r | dict(drv = m["drv"], out = m["out"]) for r, m in zip(rows, made)]

# the path of a file in fetch/, and the store path that has it
def sibling(script):
    path = beside(script)
    return path, path.removesuffix("/fetch/" + script)

# a second producer stage, for locks whose hashes pin metadata that in turn pins the files (jsr):
# `script` (a sibling of this file) runs exactly like the first stage (same environment plus
# `stage_attrs`, the path of a JSON file with `attrs`) once `inputs` (.drv paths) are built. What
# it submits is this producer's result, so nix/fetch.nix unwraps such fetchers with one more outputOf.
def stage(name, script, attrs, inputs):
    drv_name = name + ".drv"
    attrs_file = sh_out("printf %s $json | jig nix-store add-text $name-attrs.json", json = to_json(attrs))
    env = {n: getenv(n) for n in ("system", "seed", "jig", "rig", "assemble", "PATH")}
    path, producers = sibling(script)
    srcs = [env["seed"], env["jig"], env["rig"], env["assemble"], producers, attrs_file]
    drv = dict(
        name = drv_name,
        system = env["system"],
        builder = env["rig"] + "/bin/rig",
        args = [path],
        outputs = {"out": {"hashAlgo": "text:sha256"}},
        inputDrvs = {d: ["out"] for d in inputs},
        inputSrcs = srcs,
        env = env | dict(
            name = drv_name,
            stage_attrs = attrs_file,
            requiredSystemFeatures = "builder-rpc-v0",
            preferLocalBuild = "1",
            outputHashMode = "text",
            outputHashAlgo = "sha256",
        ),
    )
    drv = add_drv(drv_name, drv, srcs + inputs)
    log("%s: second stage after %d inputs -> %s" % (name, len(inputs), drv))
    sh("jig nix-store submit $drv out")

# The collecting derivation, submitted as this producer's output: a floating-CA derivation in which
# rig runs assemble.star to lay out `layout` (the entries are described there). `inputs` are the .drv
# paths whose outputs `layout` refers to, `srcs` store paths it refers to that are no derivation
# outputs. nix/fetch.nix gives the paths seed, rig and assemble.
# `script`: a sibling of this file to run instead, with `attrs` as structured attrs, for outputs that
# are not a plain layout (winsdk-assemble.star unpacks msi and vsix)
def collect(name, layout, inputs, srcs = [], script = None, attrs = {}):
    seed, rig, assemble = getenv("seed"), getenv("rig"), getenv("assemble")
    path, store_path = sibling(script) if script else (assemble, assemble)
    srcs = [seed, rig, store_path] + srcs
    attrs = dict(
        name = name,
        system = getenv("system"),
        outputs = ["out"],
        seed = seed,
        layout = layout,
    ) | attrs
    drv = dict(
        name = name,
        system = getenv("system"),
        builder = rig + "/bin/rig",
        args = [path],
        outputs = {"out": {"hashAlgo": "r:sha256"}},
        inputDrvs = {d: ["out"] for d in inputs},
        inputSrcs = srcs,
        env = {"__json": to_json(attrs)},
    )
    drv = add_drv(name, drv, srcs + inputs)
    log("%s: %d entries, %d inputs -> %s" % (name, len(layout), len(inputs), drv))
    sh("jig nix-store submit $drv out")

# JSON text for a `write` entry
def json_file(to, value):
    return dict(write = to_json(value, indent = 2), to = to)

# the first row for each value of the field `key`, in the order of the rows
def uniq_by(rows, key):
    first = {}
    for r in rows:
        first.setdefault(r[key], r)
    return first.values()

# "https://host/a/b.tgz?x#y" -> "/a/b.tgz"
def url_path(url):
    return re_find("^[a-z+]+://[^/?#]*([^?#]*)", url)[1]

# the lines of a lock file, also of one with \r\n
def lines(text):
    return text.replace("\r\n", "\n").splitlines()

# the lock file of the project: `lockFile` when nix/fetch.nix gives one, else `name` in root
def lock_path(name):
    return getenv("lockFile", "") or "/".join([getenv("source"), getenv("root"), name])
