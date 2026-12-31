# bin/foo becomes a symlink to the `launch` binary (pkgs/la/launch), the real file moves to
# bin/.foo, and bin/.foo.launch is a JSON record saying what to exec and with which environment.
# Used for every script (the record names its interpreter), and for programs too when a
# dependency contributes PATH entries or env defaults.
#
# `prebuilt = "ldso"` packages (rust-bootstrap: formatelf is built with it) also go through
# here: the upstream ELF stays untouched and its launcher runs it as
#   <sysroot>/lib/ld.so --argv0 bin/foo --library-path <libc and deps> bin/.foo
# argv[0] still says bin/foo, which rustc needs to find its sysroot.
load("./core.star", "attrs", "base", "edit", "join", "normal", "note", "parent", "storerel")
load("./exports.star", "dep_dirs", "exports_of")
load("./pe.star", "pe")

# The env part of a package's launch records, the same for all of its bin/ entries:
# PATH gets every dependency that has a bin/, and each dependency's `exports.env` become
# defaults. Empty when there is nothing to set.
def _runtime_env(deps, out):
    path = [storerel(d + "/bin", out) for d in deps if exists(d + "/bin")]
    env = {"PATH": {"prepend": path}} if path else {}
    return env | {k: {"default": storerel(v, out)} for d in deps for k, v in exports_of(d).env.items()}

# the #! line of `f` becomes `#!/usr/bin/env <name>`
def _by_env(f, interp):
    edit(f, lambda text: "#!/usr/bin/env " + base(interp) + text[text.find("\n"):])

# Reads a script's #! line and decides which program should run it.
# Returns (program, args) or None when the script can stay as it is.
def _script_interp(c, f, head, owners, inject):
    line = re_sub("\\s+", " ", head.split("\n")[0][2:].strip()).split(" ")

    # /bin/sh exists everywhere (POSIX, NixOS too), so such a script needs no launcher unless
    # there is env to inject
    if line[0] == "/bin/sh" and not inject:
        return None
    interp = line[1:] if base(line[0]) == "env" else line
    store = getenv("NIX_STORE") + "/"

    # A store path that belongs to neither the package nor a dependency is a build tool that
    # leaked in: pip writes the build python into console scripts, xz's configure writes the build
    # sh into POSIX_SHELL. For a cross build that program cannot even run, so the line goes back
    # to `#!/usr/bin/env <name>`: whoever puts the script on PATH brings the interpreter
    if interp[0].startswith(store) and not any([interp[0].startswith(d + "/") for d in owners]):
        note("script", "bin/%s: #!%s is a build tool, not a dependency" % (base(f), interp[0]))
        _by_env(f, interp[0])
        return None

    # A bare name or /usr/bin/env name is looked up in the package and its dependencies, never on
    # the build PATH: a cross-built script must not end up pointing at the build machine's python.
    if interp[0].startswith(store) or interp[0] == "/bin/sh":
        prog = interp[0]
    else:
        found = [p for p in [d + "/bin/" + base(interp[0]) for d in owners] if exists(p)]
        if not found:
            return None
        prog = found[0]

    # a #! into our own prefix would dangle
    if interp[0].startswith(c.out + "/"):
        _by_env(f, interp[0])
    return prog, interp[1:]

# An upstream binary in a `prebuilt = "ldso"` package: ELF with a PT_INTERP that is not ours.
def _is_foreign(c, f):
    return c.spec.get("prebuilt") == "ldso" and "INTERP" in sh_out("llvm-readelf --program-headers $f")

# The launch record for bin/<name> without the env part, or None to leave the file alone.
#   script          -> its interpreter, with the script as last argument
#   foreign ELF     -> our ld.so with --library-path over libc and the dependencies
#   our own ELF     -> itself, only when there is env to inject. argv[0] stays what the user ran,
#                      so a symlink to bin/python3 from a venv still finds its pyvenv.cfg
def _target(c, f, owners, inject):
    head = read(f, 256)
    real = "{root}/bin/." + base(f)
    if head.startswith("#!"):
        i = _script_interp(c, f, head, owners, inject)
        if not i:
            return None

        # a symlinked script runs by its real path so its $0 logic holds
        script = storerel(realpath(f), c.out) if stat(f).kind == "link" else real
        return dict(program = storerel(i[0], c.out), args = i[1] + [script])
    if not head.startswith("\x7fELF"):
        return None
    if _is_foreign(c, f):
        libdirs = [parent(c.platform.interp)] + dep_dirs(c.deps, "libDirs")
        libpath = ":".join([storerel(p, c.out) for p in libdirs])
        return dict(
            program = storerel(c.platform.interp, c.out),
            args = ["--argv0", "{self}", "--library-path", libpath, real],
        )
    return dict(program = real, argv0 = "{argv0}") if inject else None

def launchers(c):
    deps = attrs()["dependencies"]
    env = _runtime_env(deps, c.out)
    if c.platform.binfmt == "coff":
        return pe(c, env)
    bindir = c.out + "/bin"
    owners = [c.out] + deps

    # a sibling alias (python3 -> python3.14)
    def alias(f):
        return stat(f).kind == "link" and parent(normal(join(bindir, readlink(f)))) == bindir

    # not what write_launcher already made
    entries = [f for f in glob(bindir + "/*") if not base(f).startswith(".") and exists(f) and not exists("%s/.%s.launch" % (bindir, base(f)))]
    for f in [f for f in entries if not alias(f)]:
        t = _target(c, f, owners, bool(env))
        if not t:
            continue
        name = base(f)

        # bin/.<name> is in the same directory, so $ORIGIN-relative RUNPATHs keep working. The link is
        # absolute until to_store, later entries may name this one
        mv(f, bindir + "/." + name)
        ln("-s", c.platform.launch, f)
        write("%s/.%s.launch" % (bindir, name), to_json({"env": env} | t))
        note("launcher", "bin/%s -> %s" % (name, t["program"]))
