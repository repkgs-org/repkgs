load("./cargo.star", "cargo")
load("./python.star", "python")
load("../core.star", "note", "parent", "project_dir", "tool")
load("../implant.star", "implant")
load("../sys-libs.star", "TABLES", "check", "env_for")

# A Python project installed from its uv.lock (fetch.pythonDeps):
#   $out/lib/<name>/site-packages   every locked dependency, then (mode project) the project itself
#   $out/bin/<script>                entry points, run by our python with that directory first on sys.path
# Wheels are unpacked with `installer`. sdists are built here, without build isolation, so their
# PEP 517 backends are the build tools. Binary wheels contain ELFs linked elsewhere, hence
# `prebuilt = true` in nix/build-systems.nix: finish implants our dynamic linker and RUNPATH.
OPTIONS = {
    "check": {"default": [], "doc": "modules that must import from the installed layout"},
    "mode": {"default": "project", "doc": "project | env (dependencies and bin/python3 only) | dev (env whose python also imports $REPKGS_PROJECT). nix/python.nix sets it"},
    "overrides": {"default": {}, "doc": "per locked package name: {patches, env, run (shell text, in its unpacked source), configSettings} for its sdist build"},
}

def _site_packages(c):
    return "%s/lib/%s/site-packages" % (c.out, c.spec["name"])

# PYTHONPATH: the application's site-packages (filling up during build) and the build backends
def _setup(c):
    mkdir(_site_packages(c))
    setenv(
        PYTHONPATH = ":".join([_site_packages(c)] + python.tool_site_packages()),
        PYTHONDONTWRITEBYTECODE = "1",
        PYTHONNOUSERSITE = "1",
        PIP_NO_INDEX = "1",
    )
    check(project_dir(c, "pyapp"), c.spec.get("sys"))
    setenv(**env_for("python", c.deps))

def _workdir(c):
    return project_dir(c, "pyapp")

# dependencies (wheels as fetched, sdists compiled), then the project, then relink foreign ELFs
def _build(c):
    o = c.options.pyapp
    deps = o.deps
    plan = from_json(read(deps + "/plan.json"))
    built = c.build + "/wheels"
    mkdir(built)

    mode = o.mode
    for sdist in [p for p in plan if p["kind"] == "sdist"]:
        _build_sdist(c, "%s/dist/%s" % (deps, sdist["file"]), sdist["name"], built, o.overrides.get(sdist["name"]))

    # workspace members and path sources are directories of ours, git sources come fetched
    for tree in [p for p in plan if p["kind"] == "tree"]:
        dir = "%s/%s" % (c.src, tree["path"]) if tree["file"] == "" else "%s/%s" % (deps, tree["file"])
        _build_tree(c, dir, tree["name"], built, o.overrides.get(tree["name"]))
    wheels = ["%s/dist/%s" % (deps, p["file"]) for p in plan if p["kind"] == "wheel"] + glob(built + "/*.whl")
    for wheel in wheels:
        _install_wheel(c, wheel, scripts = mode != "project")

    if mode == "project":
        sh(
            "$py -m build --wheel --no-isolation --skip-dependency-check --outdir $dist .",
            py = tool("python3"),
            dist = c.build + "/project",
        )
        _install_wheel(c, glob(c.build + "/project/*.whl")[0], scripts = True)
    else:
        _env_python(c, mode)

    # the test phase imports them before finish would get to it
    implant(c)

def _python_root(c):
    return [d.root for d in c.deps if d.name.startswith("cpython")][0]

# bin/python3 as a sh wrapper that sets PYTHONPATH. A pyvenv.cfg would pin an absolute `home`
def _env_python(c, mode):
    python_root = _python_root(c)
    dev = "${REPKGS_PROJECT:+$REPKGS_PROJECT:$REPKGS_PROJECT/src:}" if mode == "dev" else ""
    mkdir(c.out + "/bin")
    text = """#!/bin/sh
here=$(cd "$(dirname "$0")" && pwd -P)
export PYTHONPATH="%s$here/../lib/%s/site-packages${PYTHONPATH:+:$PYTHONPATH}"
exec %s/bin/python3 "$@"
""" % (dev, c.spec["name"], python_root)
    write(c.out + "/bin/python3", text)
    chmod("+x", c.out + "/bin/python3")
    ln("-s", "python3", c.out + "/bin/python")

# `pyapp.check`: modules that must import with the final layout
def _test(c):
    for module in c.options.pyapp.check:
        sh("PYTHONPATH=$path $py -c $code", path = _site_packages(c), py = tool("python3"), code = "import " + module)

# entry points: `installer` wrote them with a `#!python3` placeholder; point them at our
# interpreter and put the site-packages first, relative to the script itself
def _install(c):
    python_root = _python_root(c)
    dev = "; p = os.environ.get('REPKGS_PROJECT'); sys.path[0:0] = [p, os.path.join(p, 'src')] if p else []" if c.options.pyapp.mode == "dev" else ""
    prelude = "import os, sys; sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), '../lib/%s/site-packages'))%s" % (c.spec["name"], dev)
    for script in glob(c.out + "/bin/*"):
        if stat(script).kind != "file":
            continue
        lines = read(script).splitlines()
        if not lines or not re_find("^#!.*python", lines[0]):
            continue
        write(script, "\n".join(["#!%s/bin/python3" % python_root, prelude] + lines[1:]))
        chmod("+x", script)

# one sdist -> a wheel in `outdir`, built in its own scratch dir
def _build_sdist(c, tarball, name, outdir, ov):
    note("sdist", name)
    dir = "%s/sdist/%s" % (c.build, name)
    mkdir(dir)
    sh("bsdtar -xf $tarball -C $dir --strip-components 1")
    scoped(_build_wheel, c, dir, name, outdir, ov)

def _build_tree(c, src, name, outdir, ov):
    note("tree", name)
    dir = "%s/sdist/%s" % (c.build, name)
    rm("-rf", dir)
    mkdir(parent(dir))
    cp("-r", "--no-preserve=mode", src, dir)
    scoped(_build_wheel, c, dir, name, outdir, ov)

# `ov`: this package's pyapp.overrides entry (patches, env, run, configSettings)
def _build_wheel(c, dir, name, outdir, ov):
    cd(dir)
    ov = ov or {}
    for p in ov.get("patches") or []:
        sh("patch -p1 -i $p")
    if ov.get("run"):
        scoped(sh_phase, name, ov["run"])

    # maturin / setuptools-rust sdists: crates were vendored by fetch/pypi-vendor.star, and cargo is
    # set up as for a cargo package (offline, our linkers, the target's std when cross compiling)
    vendor = "%s/vendor/%s" % (c.options.pyapp.deps, name)
    if exists(vendor):
        cargo.configure(c, vendor, "%s/cargo-home/%s" % (c.build, name))
        setenv(MATURIN_PEP517_ARGS = "--interpreter %s --auditwheel skip" % python.maturin_interpreter())
    settings = TABLES["python"].get(name, {}).get("configSettings", {}) | (ov.get("configSettings") or {})
    setenv(**(ov.get("env") or {}))
    sh(
        "$py -m build --wheel --no-isolation --skip-dependency-check --outdir $outdir $settings .",
        py = tool("python3"),
        settings = ["-C%s=%s" % (k, v) for k, v in settings.items()],
    )

# unpack a wheel into the application's site-packages. installer only knows prefix layouts
# (lib/python3.x/site-packages, bin), so stage and move; dependency scripts are dropped,
# the project's own land in $out/bin
def _install_wheel(c, wheel, scripts = False):
    stage = c.build + "/stage"
    rm("-rf", stage)
    sh("$py -m installer --prefix $stage --no-compile-bytecode $wheel", py = tool("python3"))

    # namespace packages (sphinxcontrib/, google/) come in pieces from several wheels: merge trees
    for sp in glob(stage + "/lib/python3*/site-packages", dirs = True):
        cp("-rlf", sp + "/.", _site_packages(c))
        rm("-rf", sp)
    if scripts and exists(stage + "/bin"):
        mkdir(c.out + "/bin")
        for f in glob(stage + "/bin/*"):
            mv(f, c.out + "/bin/")

pyapp = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    build = _build,
    test = _test,
    install = _install,
)
