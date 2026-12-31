# repkgs dev: no second description of a build. The derivation's own `rig build main.star` runs with
# arguments: `start` is prepare and the setups, `phase <name>` one phase (builder/main.star, _dev).
# The shell is `sh` with the environment of the build.
# The .drv is unresolved, so structuredAttrs holds CA placeholders where input paths go:
# _resolve_placeholders computes them as Nix does and substitutes the realised paths, which is
# the part nix-shell on the .drv cannot do
load("./nix.star", "ROOT", "XP", "cache_args", "jigd_socket", "platform_arg", "status")

# CA inputs are placeholders until Nix resolves the derivation: realise the inputs, compute
# "/" + nix32(sha256("nix-upstream-output:<drv hash>:<name>[-<out>]")) for each. A dynamic
# derivation input's placeholder is the one left over, a package has at most one
def _resolve_placeholders(v, attrs_json):
    static_in = []
    dynamic_in = []
    for path, want in v["inputs"]["drvs"].items():
        # newer nix prints inputs as store basenames
        d = "/nix/store/" + path.split("/")[-1]
        if want["outputs"]:
            static_in.append("%s^%s" % (d, ",".join(want["outputs"])))
        for o, w in want["dynamicOutputs"].items():
            dynamic_in.append("%s^%s^%s" % (d, o, ",".join(w["outputs"])))
    argv = XP + ["build", "--no-link", "--json"] + cache_args() + static_in + dynamic_in
    built = from_json(sh_out("nix $argv"))
    clear = []
    paths = []
    dynamic = []
    for b in built:
        if type(b["drvPath"]) != "string":
            dynamic.extend(b["outputs"].values())
            continue
        base = b["drvPath"].split("/")[-1]
        drv_hash = base[:32]
        name = base.removesuffix(".drv")[33:]
        for out, path in b["outputs"].items():
            clear.append("nix-upstream-output:%s:%s" % (drv_hash, name if out == "out" else name + "-" + out))
            paths.append(path)

    # one nix eval for all hashes
    expr = "[%s]" % " ".join(['"%s"' % s for s in clear])
    ph = 'map (s: "/" + builtins.convertHash { hash = builtins.hashString "sha256" s; hashAlgo = "sha256"; toHashFormat = "nix32"; })'
    phs = from_json(sh_out("nix $XP eval --json --expr $expr --apply $ph"))
    known = dict(zip(phs, paths))
    found = [m[1] for m in re_find_all("(/[0-9a-df-np-sv-z]{52})\\b", attrs_json)]
    left = [p for p in {p: None for p in found} if p not in known]
    if len(left) != len(dynamic):
        fail("placeholders left unresolved: %s" % " ".join(left))
    return known | dict(zip(left, dynamic))

# lay out <top> like the sandbox: .attrs.json with outputs under <top>/outputs, and bin/ with the
# commands `phases` and `phase`. Kept per .drv: same drv, nothing to do
def _dev_tree(d, top):
    stamp = top + "/drv"
    if exists(stamp) and read(stamp) == d:
        return
    show = from_json(sh_out("nix $XP derivation show $d"))
    v = show.get("derivations", show).values()[0]
    raw = to_json(v["structuredAttrs"])
    found = _resolve_placeholders(v, raw)

    def resolve(text):
        for ph, path in found.items():
            text = text.replace(ph, path)
        return text

    attrs = from_json(resolve(raw))
    rig = resolve(" ".join([v["builder"]] + v["args"]))
    mkdir(top + "/outputs")
    mkdir(top + "/bin")
    attrs["outputs"] = {o: "%s/outputs/%s" % (top, o) for o in v["outputs"]}

    # `package` is where prepare points c.out on a second entry: the same prefix a first entry installs to
    attrs["package"] = top + "/prefix"
    write(top + "/.attrs.json", to_json(attrs))
    commands = ["%s/bin/%s" % (top, c) for c in ["start", "phases", "phase"]]
    for f in commands:
        write(f, "#!/bin/sh\nexec %s %s \"$@\"\n" % (rig, f.split("/")[-1]))
    chmod("+x", commands)
    write(stamp, d)

# runs the command with env as its whole environment, as `env -i` does, but the log does not show each value.
# Gives the exit code
def _clean(env, *command):
    def run():
        names = [e.partition("=")[0] for e in sh_out("env -0").split("\0") if e]
        unsetenv(*[n for n in names if n != "PWD"])
        setenv(**env)
        sh("$command")

    return status(lambda: scoped(run))

def dev(attr, *cmds, for_ = None, fresh = False, reset = False):
    """the package's build by hand in a tree that stays (tools/repkgs/README.md)

    --for P: platform
    --fresh: remove the tree first
    --reset: unpack and patch the source again, keep the rest
    CMDS: shell text to run instead of an interactive shell"""
    cache = getenv("XDG_CACHE_HOME", None)
    if cache == None:
        cache = getenv("HOME") + "/.cache"
    top = "%s/repkgs/dev/%s-%s" % (cache, attr, "native" if for_ == None else for_)
    if fresh:
        rm("-rf", top)
    if reset:
        sh("rm -rf -- $top/source $top/build $top/outputs")
    mkdir(top)

    # rooted: with keep-outputs the .drv holds the inputs while the tree exists
    argv = [ROOT] + XP + ["-A", attr] + platform_arg(for_) + ["--add-root", top + "/drv-root", "--indirect"]
    d = sh_out("nix-instantiate $argv")
    _dev_tree(realpath(d), top)
    sock = jigd_socket()
    sandbox = {"NIX_BUILD_TOP": top, "NIX_ATTRS_JSON_FILE": top + "/.attrs.json", "NIX_STORE": "/nix/store"}
    if sock != None:
        sandbox["JIG_SOCK"] = sock
    cd(top)
    code = _clean(sandbox, top + "/bin/start")
    if code:
        return code
    build = from_json(read(top + "/env.json"))
    env = build | sandbox | {"PATH": "%s/bin:%s" % (top, build["PATH"]), "TERM": getenv("TERM", "dumb"), "PS1": attr + "$ "}
    cd(from_json(read(top + "/dev.json"))["start"])
    if not cmds:
        print("repkgs dev: %s. `phases` lists them, `phase <name>` runs one" % getenv("PWD"))
        return _clean(env, "/bin/sh", "-i")
    return _clean(env, "/bin/sh", "-ec", " ".join(cmds))
