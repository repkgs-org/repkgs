# Builds one package: `rig build builder/main.star` with the structured attributes of nix/package.nix.
# prepare, the setup of each build system in `uses`, the phases, finish. What a later phase sees of
# an earlier one: README.md of pkgs/ri/rig, State
load("./core.star", "attrs", "note")
load("./env.star", "compiler_caches")
load("./exports.star", "dep_closure")
load("./finish.star", "finish", "finish_tests")
load("./prepare.star", "prepare")

# the struct with the name of the file, or all of the file
def _module(name, path):
    m = load_module(path)
    own = getattr(m, name, None)
    return own if type(own) == "struct" else m

def _phase(c, p, modules, systems, workdir):
    inline = type(p) == "dict"
    name = _name(p)
    note("phase", name)
    if inline:
        cd(workdir(c))
        vars = dict(src = c.src, build = c.build, njobs = c.njobs, testsRun = c.testsRun, cache = c.cache)
        for k in p.get("vars") or {}:
            if k in vars:
                fail("phase %s: vars has %s, and the phase has it already" % (name, k))
        sh_phase(name, p["run"], modules = modules, vars = vars | (p.get("vars") or {}))
        return
    mod, _, fn = name.replace("-", "_").partition(".")
    f = getattr(modules[mod], fn, None) or fail("phase %s: the module %s has no %s" % (name, mod, fn))
    if mod in systems:
        def run():
            cd(systems[mod].workdir(c))
            f(c)

        scoped(run)
    else:
        f(c)

def _systems(a):
    return {n: _module(n, "./systems/%s.star" % n) for n in a["spec"].get("uses") or []}

# what the phases and their shell text can call: files of the builder, build systems, the package's own
def _modules(a, systems):
    return {n.replace("-", "_"): systems.get(n) or _module(n.replace("-", "_"), path) for n, path in a["modules"].items()}

# the inline phases start in the workdir of the first build system
def _workdir(systems):
    return systems.values()[0].workdir if systems else (lambda c: c.src)

def _name(p):
    return p["name"] if type(p) == "dict" else p

def _is_test(p):
    return _name(p).rpartition(".")[2] == "test"

# the build `c` after prepare and the setups
def _start(a, systems, from_tree):
    c = prepare(a, {n: s.OPTIONS for n, s in systems.items()}, from_tree)
    set_build(c)
    for n, s in systems.items():
        note("setup", n)
        mkdir(s.workdir(c))
        cd(s.workdir(c))
        s.setup(c)
    return c

def main():
    a = attrs()
    if args:
        _dev(a, *args)
        return
    spec = a["spec"]
    systems = _systems(a)
    modules = _modules(a, systems)
    from_tree = a.get("tree")
    separate = (spec.get("tests") or {}).get("separate") or False
    c = _start(a, systems, from_tree)
    start = getenv("PWD")
    for p in spec["phases"]:
        # test phases drop out when disabled or separate, and the tests derivation runs only them.
        # Cross without binfmt: prepare decided that tests cannot run
        test = _is_test(p)
        if (test and c.testsRun and not separate) if not from_tree else test:
            _phase(c, p, modules, systems, _workdir(systems))
        elif not test and not from_tree:
            _phase(c, p, modules, systems, _workdir(systems))
        cd(start)
    if from_tree:
        finish_tests(c)
    else:
        finish(c, keep_tree = separate)

# --- repkgs dev (tools/repkgs/dev.nu) ---------------------------------------------------------------
# The same build in a tree that stays, one process for each phase. dev.json in the top folder has what
# a later phase sees of an earlier one: c.spec and the changes of the environment

# names that belong to the shell of a person, not to a phase
_SHELL_ONLY = ["PWD", "OLDPWD", "SHLVL", "_"]

def _environment():
    pairs = [e.partition("=") for e in sh_out("env -0").split("\0") if e]
    return {k: v for k, _, v in pairs if k not in _SHELL_ONLY}

def _fields(s):
    return {k: getattr(s, k) for k in dir(s)}

# `start`: prepare and the setups, then the environment for the shell in env.json. `phases`: their
# names. `phase NAME`: one of them, also a test phase that the package runs in a derivation of its own
def _dev(a, verb, *names):
    top = getenv("NIX_BUILD_TOP")
    systems = _systems(a)
    phases = {_name(p): p for p in a["spec"]["phases"]}
    if verb == "phases":
        print("\n".join(list(phases)))
    elif verb == "start":
        # the second time an empty tree restores nothing, and source/ stays as edited
        keep = top + "/keep"
        mkdir(keep + "/source")
        mkdir(keep + "/build")
        c = _start(a, systems, keep if exists(top + "/source") else None)

        # rustc and go reach a jigd that is not in the sandbox only with this
        if getenv("JIG_SOCK", ""):
            setenv(**compiler_caches())
        state = {k: getattr(c, k) for k in ("out", "dest", "roots", "njobs", "src", "build", "testsRun", "cache")}
        platform = _fields(c.platform) | {"ext": _fields(c.platform.ext)}
        _save(top, dict(build = state, platform = platform, spec = c.spec, start = getenv("PWD"), env = {}))
        write(top + "/env.json", to_json(_environment()))
    elif verb == "phase" and len(names) == 1 and names[0] in phases:
        state = from_json(read(top + "/dev.json"))
        for k, v in state["env"].items():
            if v == None:
                unsetenv(k)
            else:
                setenv(**{k: v})
        p = state["platform"]
        c = new_build(
            state["spec"],
            list(systems),
            platform = struct(**(p | {"ext": struct(**p["ext"])})),
            deps = dep_closure(a["dependencies"]),
            **state["build"]
        )
        set_build(c)
        cd(state["start"])
        before = _environment()
        _phase(c, phases[names[0]], _modules(a, systems), systems, _workdir(systems))
        after = _environment()
        changed = {k: after.get(k) for k in before | after if before.get(k) != after.get(k)}
        _save(top, state | dict(spec = c.spec, env = state["env"] | changed))
    else:
        fail("phase %s: this package has %s" % (" ".join(names) or "NAME", ", ".join(list(phases))))

def _save(top, state):
    write(top + "/dev.json", to_json(state))
