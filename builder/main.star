# Builds one package: `rig build builder/main.star` with the structured attributes of nix/package.nix.
# prepare, the setup of each build system in `uses`, the phases, finish. What a later phase sees of
# an earlier one: README.md of pkgs/ri/rig, State
load("./core.star", "attrs", "note")
load("./finish.star", "finish", "finish_tests")
load("./prepare.star", "prepare")

# what shell text of an inline phase can call, beside its build systems and modules
MODULES = ["beam", "build-cache", "core", "exports", "ghc-bindist", "implant", "names"]

# the struct with the name of the file, or all of the file
def _module(name, path):
    m = load_module(path)
    own = getattr(m, name, None)
    return own if type(own) == "struct" else m

def _phase(c, p, modules, systems, workdir):
    inline = type(p) == "dict"
    name = p["name"] if inline else p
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

def main():
    a = attrs()
    spec = a["spec"]
    systems = {n: _module(n, "./systems/%s.star" % n) for n in spec.get("uses") or []}
    modules = {n.replace("-", "_"): _module(n, "./%s.star" % n) for n in MODULES}
    modules |= systems | {n.replace("-", "_"): _module(n.replace("-", "_"), path) for n, path in a["modules"].items()}
    from_tree = a.get("tree")
    separate = (spec.get("tests") or {}).get("separate") or False

    c = prepare(a, {n: s.OPTIONS for n, s in systems.items()}, from_tree)
    set_build(c)
    for n, s in systems.items():
        note("setup", n)
        mkdir(s.workdir(c))
        cd(s.workdir(c))
        s.setup(c)
    workdir = systems.values()[0].workdir if systems else (lambda c: c.src)
    start = getenv("PWD")
    for p in spec["phases"]:
        # test phases drop out when disabled or separate, and the tests derivation runs only them.
        # Cross without binfmt: prepare decided that tests cannot run
        test = (p["name"] if type(p) == "dict" else p.partition(".")[2]) == "test"
        if (test and c.testsRun and not separate) if not from_tree else test:
            _phase(c, p, modules, systems, workdir)
        elif not test and not from_tree:
            _phase(c, p, modules, systems, workdir)
        cd(start)
    if from_tree:
        finish_tests(c)
    else:
        finish(c, keep_tree = separate)
