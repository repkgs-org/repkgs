# A bun project: `bun install --offline` from fetch.bunDeps, optional `bun run <script>`, `bun test`,
# then either standalone executables (`bun.compile = { <bin> = "<entry.ts>"; }`) or the package
# tree under lib/node_modules/<name> with its package.json `bin` entries linked into bin/.
load("../core.star", "project_dir")
load("../node-common.star", "after_install", "install_tree")

OPTIONS = {
    "script": {"default": "build", "nullable": True, "doc": "package.json script `build` runs (null: none)"},
    "flags": {"default": [], "doc": "extra arguments for bun install"},
    "compile": {"default": {}, "doc": "bin name -> entry module: `bun build --compile` single executables instead of installing the tree"},
}

# bun reads packages from $BUN_INSTALL_CACHE_DIR/<name>@<version>@@@1; bun-cache.ts creates those
# entries as symlinks into the fetched tree (it runs under bun because the names involve bun's hash)
def _setup(c):
    o = c.options.bun
    cache = c.build + "/bun-cache"
    setenv(BUN_INSTALL_CACHE_DIR = cache, BUN_INSTALL = c.build + "/bun-home", DO_NOT_TRACK = "1")
    sh("bun $link $deps $cache", link = beside("bun-cache.ts"), deps = o.deps)
    sh("bun install --frozen-lockfile --offline --ignore-scripts $flags", flags = o.flags)
    after_install(c, getenv("PWD"))

def _workdir(c):
    return project_dir(c, "bun")

# bun run <bun.script> (null: nothing to build)
def _build(c):
    script = c.options.bun.script
    if script != None:
        sh("bun run $script")

# bun test
def _test(c):
    sh("bun test")

# compiled executables, or the package tree with its bin links
def _install(c):
    o = c.options.bun
    if not o.compile:
        install_tree(c)
        return
    mkdir(c.out + "/bin")
    for name, entry in o.compile.items():
        sh("bun build --compile --minify $entry --outfile $out_file", out_file = c.out + "/bin/" + name)

bun = struct(OPTIONS = OPTIONS, setup = _setup, workdir = _workdir, build = _build, test = _test, install = _install)
