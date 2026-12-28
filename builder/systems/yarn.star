# yarn (classic) install --offline from fetch.yarnDeps (`yarn.deps`: an offline mirror directory,
# yarn checks each tarball against yarn.lock's integrity), `yarn run <script>`, `yarn test`, and
# the pruned package as lib/node_modules/<name> with its bin links.
# `yarn install --offline --frozen-lockfile` against the mirror
load("../core.star", "project_dir")
load("../node-common.star", "after_install", "install_tree")

OPTIONS = {
    "script": {"default": "build", "nullable": True, "doc": "package.json script `build` runs (null: none)"},
    "flags": {"default": [], "doc": "extra arguments for yarn install"},
}

def _setup(c):
    o = c.options.yarn
    setenv(
        YARN_CACHE_FOLDER = c.build + "/yarn-cache",
        YARN_YARN_OFFLINE_MIRROR = o.deps,
        YARN_ENABLE_PROGRESS_BARS = "false",
        YARN_DISABLE_SELF_UPDATE_CHECK = "true",
        NODE_OPTIONS = "--no-deprecation",
    )
    sh("yarn install --offline --frozen-lockfile --ignore-scripts --non-interactive --no-progress $flags", flags = o.flags)
    after_install(c, getenv("PWD"))

def _workdir(c):
    return project_dir(c, "yarn")

# yarn run <yarn.script> (null: nothing to build)
def _build(c):
    script = c.options.yarn.script
    if script != None:
        sh("yarn run --offline $script")

# yarn test
def _test(c):
    sh("yarn test --offline")

# pruned to production dependencies, as lib/node_modules/<name>
def _install(c):
    sh(
        "yarn install --offline --frozen-lockfile --ignore-scripts --production --non-interactive --no-progress $flags",
        flags = c.options.yarn.flags,
    )
    install_tree(c)

yarn = struct(OPTIONS = OPTIONS, setup = _setup, workdir = _workdir, build = _build, test = _test, install = _install)
