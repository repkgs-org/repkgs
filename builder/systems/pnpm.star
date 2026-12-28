# pnpm install --offline against fetch.pnpmDeps as a file:// registry (`pnpm.deps`, pnpm checks each
# tarball against pnpm-lock.yaml's integrity), `pnpm run <script>`, `pnpm test`, and the pruned
# package as lib/node_modules/<name> with its bin links.
load("../core.star", "project_dir")
load("../node-common.star", "after_install", "install_tree")

OPTIONS = {
    "script": {"default": "build", "nullable": True, "doc": "package.json script `build` runs (null: none)"},
    "flags": {"default": [], "doc": "extra arguments for pnpm install"},
}

# pnpm 10 reads npm_config_*, 11 only pnpm_config_*
def _conf(settings):
    return {prefix + k: v for k, v in settings.items() for prefix in ["npm_config_", "pnpm_config_"]}

def _setup(c):
    o = c.options.pnpm
    setenv(**_conf(dict(
        # pnpm 11 wants a host part (it names a cache dir) and opens tarballs at the URL minus
        # "file:", so "file:/" + store path: host "nix", file //nix/store/…
        registry = "file:/%s/registry/" % o.deps,
        store_dir = c.build + "/pnpm-store",
        offline = "true",
        pm_on_fail = "ignore",  # run with our pnpm whatever version package.json's packageManager names
        minimum_release_age = "0",  # the release-age policy wants registry metadata we do not mirror
        side_effects_cache = "false",
        update_notifier = "false",
        loglevel = "warn",
    )))
    setenv(NODE_OPTIONS = "--no-deprecation")
    sh("pnpm install --offline --frozen-lockfile --ignore-scripts $flags", flags = o.flags)
    after_install(c, getenv("PWD"))

def _workdir(c):
    return project_dir(c, "pnpm")

# pnpm run <pnpm.script> (null: nothing to build)
def _build(c):
    script = c.options.pnpm.script
    if script != None:
        sh("pnpm run $script")

# pnpm test
def _test(c):
    sh("pnpm test")

# pruned to production dependencies, as lib/node_modules/<name>
def _install(c):
    sh("pnpm prune --prod --ignore-scripts")
    install_tree(c)

pnpm = struct(OPTIONS = OPTIONS, setup = _setup, workdir = _workdir, build = _build, test = _test, install = _install)
