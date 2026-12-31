# A deno application: type-checked and tested against its fetch.denoDeps DENO_DIR (`deno.deps`),
# installed as lib/<name>/ (project tree + that DENO_DIR) with a bin/<bin> launcher per
# `deno.entry` (bin name -> module path) running `deno run --cached-only` on it. pkgs.deno must be
# a dependency. No `deno compile` yet: it splices into upstream's denort ELF, which would need
# relinking first.
# DENO_DIR: a writable copy of deno.deps (deno adds gen/ and *_cache_v2 next to npm/ and remote/)
load("../core.star", "dep_root", "project_dir", "write_launcher")

OPTIONS = {
    "entry": {"default": {}, "doc": "bin name -> module path: each becomes bin/<name> running `deno run` on it"},
    "permissions": {"default": ["-A"], "doc": "permission flags for run and test"},
    "check": {"default": True, "doc": "deno check the entry points"},
    "flags": {"default": [], "doc": "extra arguments for deno run and deno test"},
}

def _setup(c):
    o = c.options.deno
    deno_dir = c.build + "/deno-dir"
    cp("-r", o.deps, deno_dir)
    chmod("-R", "u+w", deno_dir)
    setenv(DENO_DIR = deno_dir, DENO_NO_UPDATE_CHECK = "1", NO_COLOR = "1")

def _workdir(c):
    return project_dir(c, "deno")

# type-check the entry points unless deno.check = false
def _build(c):
    o = c.options.deno
    if o.check and o.entry:
        sh("deno check --cached-only --frozen $entries", entries = o.entry.values())

# deno test
def _test(c):
    o = c.options.deno
    sh("deno test --cached-only --frozen $permissions $flags", permissions = o.permissions, flags = o.flags)

# lib/<name>/ = project + its DENO_DIR; bin/<bin> = launch record running deno on the entry module
def _install(c):
    o = c.options.deno
    deno = dep_root(c, "deno", "deno applications run on it")
    app = "%s/lib/%s" % (c.out, c.spec["name"])
    mkdir(app.rpartition("/")[0])
    cp("-r", project_dir(c, "deno"), app)
    cp("-r", o.deps, app + "/deno-dir")
    config = ["--config=%s/%s" % (app, f) for f in ["deno.json", "deno.jsonc"] if exists(app + "/" + f)]
    for name, module in o.entry.items():
        args = ["run", "--cached-only", "--frozen"] + config + o.permissions + o.flags + [app + "/" + module]
        write_launcher(c, name, deno + "/bin/deno", args, {"DENO_DIR": app + "/deno-dir", "DENO_NO_UPDATE_CHECK": "1"})

deno = struct(OPTIONS = OPTIONS, setup = _setup, workdir = _workdir, build = _build, test = _test, install = _install)
