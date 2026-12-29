# The producers of builder/fetch/ end to end, on locks of real-world size (JIG_NIX_STORE_OFFLINE:
# no daemon).
load("./fixtures.star", "cargo_lock", "go_sum", "uv_lock")

_MARKER_ENV = {
    "python_full_version": "3.13.1",
    "python_version": "3.13",
    "sys_platform": "linux",
    "platform_system": "Linux",
    "platform_machine": "x86_64",
    "os_name": "posix",
    "implementation_name": "cpython",
    "implementation_cap": "CPython",
    "platform_release": "",
    "extra": "",
}

_EVALUATE = 'load("pep508.star", "evaluate"); [evaluate(m, from_json(args[1])) for m in from_json(args[0])]'

def _check(r):
    if r.code:
        fail("exit code %d\n%s%s" % (r.code, r.out, r.err))

def _produce(rig, script, vars):
    def run():
        setenv(**vars)
        _check(sh_result("$exe $script", exe = rig + "/bin/rig", script = beside("../builder") + "/" + script))

    scoped(run)

def benches(tmp, rig):
    src = tmp + "/psrc"
    mkdir(src)
    write(src + "/Cargo.lock", cargo_lock(600))
    go = go_sum(900)
    write(src + "/go.sum", go.sum)
    write(tmp + "/go-locks.toml", to_toml(go.locks))
    uv = uv_lock(300)
    write(src + "/uv.lock", to_toml(uv))
    write(src + "/pyproject.toml", to_toml({"project": {"name": "project", "version": "0"}}))
    fake = "/nix/store/" + "x" * 32
    vars = {
        "source": src,
        "root": ".",
        "system": "x86_64-linux",
        "cpu": "x86_64",
        "pythonVersion": "3.13.1",
        "extras": "",
        "groups": "",
        "sdist": "",
        "git": "",
        "prefer": "wheel",
        "environ": "{}",
        "seed": fake + "-seed",
        "jig": fake + "-jig",
        "rig": fake + "-rig",
        "assemble": fake + "-assemble.star",
        "locks": tmp + "/go-locks.toml",
    }
    markers = [d["marker"] for p in uv["package"] for d in p.get("dependencies", []) if "marker" in d]

    def evaluate():
        _check(sh_result(
            "$exe --path $builder -c $_EVALUATE $markers $env",
            exe = rig + "/bin/rig",
            builder = beside("../builder"),
            markers = to_json(markers),
            env = to_json(_MARKER_ENV),
        ))

    one = lambda name, note, script: struct(name = name, note = note, run = lambda: _produce(rig, script, vars))
    return [
        one("producer/cargo-vendor", "600 crates", "fetch/cargo.star"),
        one("producer/go-modules", "900 modules", "fetch/go.star"),
        one("producer/python-deps", "300 packages", "fetch/pypi.star"),
        struct(name = "pep508/evaluate", note = "%d markers" % len(markers), run = evaluate),
    ]
