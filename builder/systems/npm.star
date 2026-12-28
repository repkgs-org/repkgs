# npm ci from fetch.npmDeps (`npm.deps`: a package-lock.json whose `resolved` point at store
# tarballs; npm checks each against the lock's integrity), `npm run <script>`, `npm test`, and the
# pruned package as lib/node_modules/<name> with its bin links.
# offline `npm ci` against the rewritten lock
load("../core.star", "project_dir")
load("../node-common.star", "after_install", "install_tree")

OPTIONS = {
    "script": {"default": "build", "nullable": True, "doc": "package.json script `build` runs (null: none)"},
    "flags": {"default": [], "doc": "extra arguments for npm ci"},
}

def _setup(c):
    o = c.options.npm
    setenv(
        npm_config_cache = c.build + "/npm-cache",
        npm_config_offline = "true",
        npm_config_progress = "false",
        npm_config_audit = "false",
        npm_config_fund = "false",
        npm_config_update_notifier = "false",
        npm_config_loglevel = "warn",
        NODE_OPTIONS = "--no-deprecation",
    )
    cp(o.deps + "/package-lock.json", "package-lock.json")
    chmod("u+w", "package-lock.json")  # npm prune rewrites it
    sh("npm ci --ignore-scripts $flags", flags = o.flags)
    after_install(c, getenv("PWD"))

def _workdir(c):
    return project_dir(c, "npm")

# npm run <npm.script> (null: nothing to build)
def _build(c):
    script = c.options.npm.script
    if script != None:
        sh("npm run $script")

# npm test
def _test(c):
    sh("npm test")

# pruned to production dependencies, as lib/node_modules/<name>
def _install(c):
    sh("npm prune --omit=dev --ignore-scripts")
    install_tree(c)

npm = struct(OPTIONS = OPTIONS, setup = _setup, workdir = _workdir, build = _build, test = _test, install = _install)
