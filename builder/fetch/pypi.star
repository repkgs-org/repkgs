# Producer for fetch.pythonDeps (arguments: nix/fetch.nix). Walks the project's runtime closure
# in uv.lock and picks a wheel or sdist per package; path and git sources become source trees.
# Second stage pypi-vendor.star vendors crates for sdists that ship a Cargo.lock.
# Output: dist/<file>…, vendor/<name>/…, plan.json [{name, version, file, kind: wheel|sdist|tree, path}]
load("./dyn-drv.star", "fetchurls", "json_file", "lock_path", "stage")
load("../pep508.star", "evaluate")
load("../sys-libs.star", "sdist_packages")

NO_MATCH = 999

def main():
    lock = from_toml(read(lock_path("uv.lock")))
    pyproject = lock_path("pyproject.toml")
    pyproject = from_toml(read(pyproject)) if exists(pyproject) else {}
    if lock.get("version", 0) < 1:
        fail("pythonDeps: uv.lock has no `version`, too old")

    python, cpu = getenv("pythonVersion"), getenv("cpu")
    marker_env = dict(
        python_full_version = python,
        python_version = ".".join(python.split(".")[:2]),
        sys_platform = "linux",
        platform_system = "Linux",
        platform_machine = cpu,
        os_name = "posix",
        implementation_name = "cpython",
        implementation_cap = "CPython",
        implementation_version = python,
        platform_release = "",
        platform_version = "",
        extra = "",
    ) | from_json(getenv("environ"))
    git = dict([line.split("=", 1) for line in getenv("git").splitlines() if line])
    project = project_entry(lock, pyproject)
    dependencies = list(project.get("dependencies", []))
    for group in csv("groups"):
        dependencies += project.get("dev-dependencies", {}).get(group, [])
    needed = runtime_closure(lock["package"], project | dict(dependencies = dependencies), csv("extras"), marker_env)
    force_sdist = pyproject.get("tool", {}).get("uv", {}).get("no-binary-package", []) + sdist_packages() + csv("sdist")

    plan = []
    trees = []
    for p in needed:
        name, version, source = p["name"], p["version"], p.get("source", {})
        dir = source.get("editable", source.get("directory", source.get("virtual")))
        if dir != None:
            trees.append(dict(name = name, version = version, file = "", kind = "tree", path = dir))
        elif source.get("git") != None:
            if name not in git:
                fail("pythonDeps: %s is a git source nix/python.nix did not fetch" % name)
            trees.append(dict(name = name, version = version, file = "dist/" + name, kind = "tree", path = git[name]))
        else:
            kind, artefact = choose_artefact(p, name in force_sdist, getenv("prefer") == "sdist", python, cpu)
            plan.append(dict(
                name = name,
                version = version,
                file = url_decode(artefact["url"].split("/")[-1]),
                kind = kind,
                url = artefact["url"],
                sha256 = artefact["hash"].removeprefix("sha256:"),
            ))
    plan = fetchurls(plan)
    sdists = [p for p in plan if p["kind"] == "sdist"]
    log("pythonDeps: %d packages, %s from sdist, %s from trees" % (
        len(plan),
        " ".join([p["name"] for p in sdists]),
        " ".join([t["name"] for t in trees]),
    ))

    linked = [t for t in trees if t["file"]]
    layout = [dict(link = p["out"], to = "dist/" + p["file"]) for p in plan]
    layout += [dict(link = t["path"], to = t["file"]) for t in linked]
    layout.append(json_file(
        "plan.json",
        [dict(name = p["name"], version = p["version"], file = p["file"], kind = p["kind"], path = "") for p in plan] + trees,
    ))
    stage(
        "python-deps",
        "pypi-vendor.star",
        dict(
            layout = layout,
            drvs = [p["drv"] for p in plan],
            srcs = [t["path"] for t in linked],
            sdists = [dict(name = p["name"], out = p["out"]) for p in sdists],
            trees = [
                dict(name = t["name"], dir = t["path"] if t["file"] else getenv("source") + "/" + t["path"])
                for t in trees
            ],
        ),
        [p["drv"] for p in sdists],
    )

def csv(name):
    return [v for v in getenv(name).split(",") if v]

# "a%2Bb" -> "a+b", for the ASCII names of wheels and sdists
def url_decode(text):
    parts = text.split("%")
    return parts[0] + "".join([chr(int(p[:2], 16)) + p[2:] for p in parts[1:]])

# runtime closure from the project's entry over `dependencies` whose markers hold. uv may fork
# a name into several entries: the edge's version or the entry's resolution-markers pick ours
def runtime_closure(lock_packages, project, extras, marker_env):
    packages = {}
    markers = []
    for p in lock_packages:
        packages.setdefault(p["name"], []).append(p)
        markers += p.get("resolution-markers", [])
        groups = p.get("optional-dependencies", {}).values() + p.get("dev-dependencies", {}).values()
        for edges in [p.get("dependencies", [])] + groups:
            markers += [e["marker"] for e in edges if "marker" in e]

    # a lock repeats a handful of distinct markers hundreds of times: evaluate each once
    holds = {m: evaluate(m, marker_env) for m in set(markers)}

    def edges_of(package, extras):
        edges = list(package.get("dependencies", []))
        for e in extras:
            edges += package.get("optional-dependencies", {}).get(e, [])
        return [e for e in edges if "marker" not in e or holds[e["marker"]]]

    # the entry of a name, and the extras already expanded for it
    entries = {}
    expanded = {}

    def next(edge):
        name, wanted = edge["name"], edge.get("extra", [])
        if name in entries and all([e in expanded[name] for e in wanted]):
            return []
        candidates = packages[name]
        if "version" in edge:
            ours = [p for p in candidates if p["version"] == edge["version"]]
        elif len(candidates) == 1:
            ours = candidates
        else:
            ours = [p for p in candidates if any([holds[m] for m in p.get("resolution-markers", [])])]
            if len(ours) != 1:
                fail("pythonDeps: %s has %s in uv.lock and resolution-markers pick %d of them" % (
                    name,
                    ", ".join([p["version"] for p in candidates]),
                    len(ours),
                ))
        entries[name] = ours[0]
        expanded[name] = expanded.get(name, []) + wanted
        return edges_of(ours[0], wanted)

    closure(edges_of(project, extras), next, key = to_json)
    return entries.values()

# the lock entry for the project being built (source editable/virtual ".", or by normalised name)
def project_entry(lock, pyproject):
    name = re_sub("[-_.]+", "-", pyproject.get("project", {}).get("name", "").lower())
    for p in lock["package"]:
        source = p.get("source", {})
        if p["name"] == name or "." in (source.get("editable"), source.get("virtual")):
            return p
    fail("pythonDeps: uv.lock has no entry for the project", name)

# (kind, {url, hash}): the sdist when preferred or forced (a forced package still takes a pure
# wheel: nothing to link), otherwise the best-ranked compatible wheel, otherwise the sdist
def choose_artefact(package, force_sdist, prefer_sdist, python, cpu):
    source = package.get("source", {})
    if source.get("registry") == None:
        fail("pythonDeps: %s comes from %s, not a registry; uv.lock records no hash for that" % (package["name"], to_json(source)))
    ranked = [(wheel_rank(w["url"].split("/")[-1], python, cpu), w) for w in package.get("wheels", [])]
    ranked = sorted([r for r in ranked if r[0] < NO_MATCH], key = lambda r: r[0])
    sdist = package.get("sdist")
    if sdist != None and (prefer_sdist or not ranked or force_sdist and ranked[0][0] != 0):
        return "sdist", sdist
    if ranked:
        return "wheel", ranked[0][1]
    fail("pythonDeps: %s %s: no wheel for cp%s linux/%s and no sdist" % (package["name"], package["version"], python, cpu))

# 0 pure python, 1 built for exactly our cpython, 2 abi3/none for our cpu, NO_MATCH otherwise.
# Wheel names are <name>-<version>[-<build>]-<python tag>-<abi tag>-<platform tag>.whl, tags dot-separated sets
def wheel_rank(file, python, cpu):
    fields = file.removesuffix(".whl").split("-")
    if len(fields) < 5:
        return NO_MATCH
    pythons, abi, platforms = fields[-3].split("."), fields[-2], fields[-1].split(".")
    major, minor = python.split(".")[:2]
    ours = "cp" + major + minor  # cp314

    def python_ok(tag):
        older = re_find("^cp3([0-9]+)$", tag) if abi == "abi3" else None
        return tag == ours or re_find("^py3[0-9]*$", tag) or older and int(older[1]) <= int(minor)

    if not any([python_ok(t) for t in pythons]):
        return NO_MATCH
    if abi == "none" and platforms == ["any"]:
        return 0
    if not any([re_find("^(manylinux[0-9_]*|linux)_%s$" % cpu, p) for p in platforms]):
        return NO_MATCH
    return {ours: 1, "abi3": 2, "none": 2}.get(abi, NO_MATCH)
