# PEP 517 wheel build + install (setuptools/flit/hatch via `build`, maturin directly), import check, optional pytest.
load("../core.star", "attrs", "parent", "project_dir", "tool")
load("../exports.star", "dep_closure", "exports_file")

OPTIONS = {
    "backend": {"default": "setuptools", "doc": "PEP 517 backend when pyproject.toml names none: setuptools, flit_core, maturin"},
    "module": {"default": None, "type": "string", "doc": "module the import test loads (null: the package name with - as _)"},
    "pytest": {"default": False, "doc": "also run pytest on tests/"},
}

def _site_packages(roots):
    return [d for r in roots for d in glob(r + "/lib/python3*/site-packages", dirs = True)]

# those of the python build tools on PATH (PEP 517 backends and friends) and of what they
# propagate: a backend imports its own dependencies. pyapp.star uses this too
def _tool_site_packages():
    on_path = [parent(p) for p in getenv("PATH").split(":")]
    return _site_packages([d.root for d in dep_closure([r for r in on_path if _site_packages([r])])])

# PYTHONPATH = dependencies' site-packages, cwd = `python.root`
def _setup(c):
    setenv(PYTHONDONTWRITEBYTECODE = "1", PIP_NO_INDEX = "1")

    # python deps and build backends are packages with a site-packages dir. The source tree comes
    # last so a backend can build itself (flit_core, setuptools) before any of the stack exists
    root = project_dir(c, "python")
    own = [p for p in (root, root + "/src") if exists(p)]
    setenv(PYTHONPATH = ":".join(_site_packages([d.root for d in c.deps]) + _tool_site_packages() + own))

def _workdir(c):
    return project_dir(c, "python")

# Python runs by its full path (tool("python3")): sys.executable comes from argv[0], and `installer`
# writes it into scripts. By the bare name the launcher gives bin/.python3.14

# pythonX.Y: cross, maturin does not run the interpreter and wants the version in the name
def _maturin_interpreter():
    return "python" + sh_out("""python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])'""")

# build one wheel into the build dir: `python -m build` for PEP 517 backends, `maturin build` for maturin
def _build(c):
    o = c.options.python
    dist = c.build + "/dist"
    if o.backend == "maturin":
        # maturin's PEP 517 backend only shells out to `maturin`. Call it directly. cargo setup came from `uses`.
        # auditwheel=skip: the wheel is installed into this closure, not shipped to PyPI. Bundling our libunwind is wrong.
        sh(
            "maturin build --release --offline -j$n --interpreter $interpreter --auditwheel skip -o $dist",
            n = c.njobs,
            interpreter = _maturin_interpreter(),
        )
    elif o.backend == "flit_core":
        # flit_core builds wheels stand-alone: no `build`/`pyproject_hooks` needed (bootstraps the stack)
        sh("$py -m flit_core.wheel --outdir $dist .", py = tool("python3"))
    else:
        sh("$py -m build --wheel --no-isolation --skip-dependency-check --outdir $dist .", py = tool("python3"))

# install the wheel into $out with `installer`, or unzip it when installer is not packaged yet.
# Bytecode compiled here, source paths in it relative to the prefix like the stdlib's
def _install(c):
    whl = glob(c.build + "/dist/*.whl")[0]
    py = tool("python3")
    if sh_ok('$py -c "import installer"'):
        sh("$py -m installer --prefix $prefix --no-compile-bytecode $whl", prefix = c.out)
    else:
        ver = sh_out("""python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])'""")
        sp = "%s/lib/python%s/site-packages" % (c.out, ver)
        mkdir(sp)
        sh("bsdtar -xf $whl -C $sp")
    sh("$py -m compileall -q -o 0 -o 1 -s $prefix $lib", prefix = c.out, lib = c.out + "/lib")

    # entry-point scripts run under another package's interpreter and get re-exec'd by path (meson
    # --internal), so no env var will do: each script puts our and our python dependencies'
    # site-packages on sys.path itself, relative to its own location
    store = getenv("NIX_STORE")
    rels = [
        ".." + p[len(c.out):] if p.startswith(c.out) else "../../" + p.removeprefix(store + "/")
        for p in _site_packages([c.out] + [d.root for d in c.deps])
    ]
    boot = "import os, sys; sys.path[0:0] = [os.path.join(os.path.dirname(os.path.realpath(__file__)), p) for p in RELS]".replace("RELS", to_json(rels), 1)
    for f in glob(c.out + "/bin/*"):
        if stat(f).kind != "file":
            continue
        text = read(f)
        if not text.startswith("#!"):
            continue
        lines = text.splitlines()
        if "python" not in lines[0]:
            continue

        # installer wrote sys.executable, the build machine's python when cross
        interp = "#!/usr/bin/env python3" if c.platform.cross else lines[0]
        write(f, "\n".join([interp, boot] + lines[1:]))

    # an import needs the imports below it: whoever depends on (or runs) this module gets our
    # dependencies' site-packages too. finish merges this into the final exports.json
    mkdir(c.out + "/nix-support")
    write(exports_file(c.out), to_json({"propagate": attrs()["dependencies"]}, indent = 2))

# runs after install: imports from $out, not from the source tree
def _test(c):
    o = c.options.python
    mod = o.module if o.module != None else c.spec["name"].replace("-", "_")
    cd(c.build)
    setenv(PYTHONPATH = ":".join(_site_packages([c.out]) + [getenv("PYTHONPATH")]))
    sh("$py -c $code", py = tool("python3"), code = "import " + mod)
    if o.pytest:
        sh("$py -m pytest -q $tests", py = tool("python3"), tests = c.src + "/tests")

python = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    build = _build,
    install = _install,
    test = _test,
    # for pyapp.star
    tool_site_packages = _tool_site_packages,
    maturin_interpreter = _maturin_interpreter,
)
