# The package builder's shared vocabulary: what build systems and the modules of packages load. main.star
# runs a package in one process, so the environment that a `setup` sets is there for all later phases.
# A phase gets the build `c` (prepare.star): spec out dest deps roots njobs src build platform testsRun cache
load("./exports.star", "exports_of")
load("./names.star", _linklib = "linklib", _shlib = "shlib", _shlibdir = "shlibdir")

# One log line per event in Nix's structured-log form ("@nix {json}", libutil/logging.cc), so
# `nix build`/nom show the current phase and `nix log` keeps the text. `phase` events become the
# derivation's phase, everything else an info-level message
def note(kind, msg = ""):
    if kind == "phase":
        ev = {"action": "setPhase", "phase": msg}
    else:
        ev = {"action": "msg", "level": 3, "msg": "%s: %s" % (kind, msg)}
    log("@nix " + to_json(ev))

# --- paths ------------------------------------------------------------------------------------------

def base(p):
    return p.rpartition("/")[2]

# the folder `n` levels above
def parent(p, n = 1):
    for _ in range(n):
        p = p.rpartition("/")[0] or "/"
    return p

# without `.`, `..` and `//`, and without a look at the links. `p` is absolute
def normal(p):
    out = []
    for part in p.split("/"):
        if part == "..":
            out = out[:-1]
        elif part not in ("", "."):
            out.append(part)
    return "/" + "/".join(out)

# `dir/.` stays as it is: it is in the debug data of all packages
def join(dir, p):
    return p if p.startswith("/") else dir + "/" + p

def uniq(items):
    return list({i: None for i in items})

# --- options and dependencies -----------------------------------------------------------------------

_TYPES = {"dict": "record", "NoneType": "nothing"}

def _type(v):
    return _TYPES.get(type(v), type(v))

# `given` (the package's `<bs>.*` plus nix/build-systems.nix's root/tool/deps) over a system's
# OPTIONS table: unknown names and wrong types fail here, before any phase runs
def merge_options(bs, table, given):
    known = list(table) + ["root", "tool", "deps"]
    unknown = [n for n in given if n not in known]
    if unknown:
        fail("unknown option %s.%s (have: %s)" % (bs, unknown[0], " ".join(known)))
    out = dict(given)
    for name, o in table.items():
        v = given.get(name)
        if v == None:
            if name not in given or not o.get("nullable"):
                out[name] = o["default"]
            continue
        want = o.get("type") or _type(o["default"])
        if want not in ("nothing", _type(v)):
            fail("option %s.%s is a %s, expected %s" % (bs, name, _type(v), want))
    return out

# the directory a build system works in: the source, or `<bs>.root` below it for monorepos
def project_dir(c, bs):
    return join(c.src, getattr(c.options, bs).root)

# store path of the dependency called `name` (its exports name), or an error saying why it is needed
def dep_root(c, name, why = "this build"):
    for d in c.deps:
        if d.name == name:
            return d.root
    fail("%s: pkgs.%s must be in dependencies" % (why, name))

# the derivation's structured attrs (nix/package.nix `common`)
def attrs():
    return from_json(read(getenv("NIX_ATTRS_JSON_FILE")))

# store path of the build dependency called `name`, for tools that are not a bin/ on PATH
def tool_root(name):
    for p in attrs()["buildDependencies"]:
        if exports_of(p).name == name:
            return p
    fail("buildPkgs.%s must be in buildDependencies" % name)

# --- what phases do --------------------------------------------------------------------------------

# files `names` of `dir` -> $out/bin. finish checks afterwards that every `bin` of the spec exists
def install_bins(c, dir, *names):
    mkdir(c.out + "/bin")
    for b in names:
        sh("cp $dir/$b $to", to = c.out + "/bin/" + b)

# `tests.parallel = false` -> 1, else njobs
def test_jobs(c):
    return str(1 if c.spec.get("tests", {}).get("parallel") == False else c.njobs)

# absolute path of a tool on PATH
def tool(name):
    return which(name) or fail(name + " not on PATH")

# the lines grep prints. Exit code 1 is "no match", an empty list. More is an error, and a check that
# reads only the output would take it for "nothing found"
def grep_files(*args):
    r = sh_result("grep $args")
    if r.code > 1:
        fail("grep %s exited %d: %s" % (args[0], r.code, r.err.strip()))
    return r.out.splitlines()

# file names for this build's platform (names.star)
def shlib(c, name, version = ""):
    return _shlib(c.platform, name, version)

def linklib(c, name):
    return _linklib(c.platform, name)

def shlibdir(c):
    return _shlibdir(c.platform)

# rewrite a text file in place, even one installed read-only: edit(f, lambda text: text.replace(a, b))
def edit(f, change):
    text = change(read(f))
    chmod("u+w", f)
    write(f, text)

# Build records (Config.pm, Makefile.global) name the tools configure found by store path. As
# bare names they resolve to whatever is on PATH where the record is later used
def tools_by_name(text):
    return re_sub("/nix/store/[a-z0-9]{32}-[^/]+/bin/", "", text)

def is_elf(f):
    return read(f, 4) == "\x7fELF"

def is_macho(f):
    return list(read(f, 4).elem_ords()) in ([0xcf, 0xfa, 0xed, 0xfe], [0xca, 0xfe, 0xba, 0xbe])

# store paths -> {root}/{store} templates launch expands
def storerel(p, out):
    return p.replace(out, "{root}").replace(getenv("NIX_STORE"), "{store}")

# bin/<name> as a launch record (builder/launchers.star, pkgs/la/launch): `program` with `args`
# before the user's, `env` name -> value set for it. For build systems whose entry points are not
# files with a #! line (deno modules); paths are made package-relative here
def write_launcher(c, name, program, args, vars = {}):
    rel = lambda p: storerel(p, c.out)
    mkdir(c.out + "/bin")
    record = dict(
        program = rel(program),
        args = [rel(a) for a in args],
        env = {k: {"set": rel(v)} for k, v in vars.items()},
    )
    write("%s/bin/.%s%s.launch" % (c.out, name, c.platform.ext.exe), to_json(record))
    if c.platform.binfmt == "coff":
        cp(c.platform.launch, "%s/bin/%s.exe" % (c.out, name))
    else:
        ln("-s", "-f", c.platform.launch, "%s/bin/%s" % (c.out, name))
    note("launcher", "bin/%s -> %s" % (name, program))

# --- #! lines ---------------------------------------------------------------------------------------

_ENV_LINE = "^#! ?/usr/bin/env (\\S+)(.*)$"
_ABS_LINE = "^#! ?(?:/usr(?:/local)?)?/bin/([a-z][a-z0-9.]*)(.*)$"

def _rewrite(line, first):
    m = re_find(_ENV_LINE, line)
    if m == None and first:
        m = re_find(_ABS_LINE, line)
        if m and re_find("^(sh|env)\\b", m[1]):
            return line

    # an interpreter not on PATH stays, so the failure names it
    found = which(m[1]) if m else None
    return "#!" + found + m[2] if found else line

# The sandbox only has /bin/sh, so #! lines naming `/usr/bin/env X` or an absolute interpreter are
# rewritten to the program found on PATH, arguments kept. env lines are matched anywhere in the
# file (`ruby -x` stubs), absolute ones only on the first line. The original of each rewritten
# file is saved under its new hash so `undo` can restore installed copies (a marker line inside
# the script would break escript). mtimes are preserved so make regenerates nothing
def fix_shebangs(dir, njobs = 4, undo = False):
    ledger = getenv("NIX_BUILD_TOP") + "/shebangs"
    if undo and not exists(ledger):
        return

    # installers drop the x bit, so undo looks at all files
    dir = getenv("PWD") if dir == "." else dir

    # no folder, nothing to do: a package without dependencies has no node_modules
    if not exists(dir):
        return
    files = [dir] if stat(dir).kind == "file" else [
        e.path
        for e in walk(dir)
        if e.kind == "file" and e.size <= 1023 * 1024 and (undo or e.mode & 0o100)
    ]
    pattern = "(?m)^#! ?/nix/store/" if undo else "(?m)^#! ?(/usr(/local)?)?/bin/"

    def restore(f):
        text = read(f)
        if not text.startswith("#!") and "\n#!" not in text or not re_find(pattern, text):
            return

        # only verbatim installed copies of what prepare rewrote: build systems write store shebangs too
        orig = ledger + "/" + sha256(text)
        if exists(orig):
            edit(f, lambda _: read(orig))

    def fix(f):
        text = read(f)
        if not text.startswith("#!") and "\n#!" not in text or not re_find(pattern, text):
            return
        lines = text.split("\n")
        fixed = "\n".join([_rewrite(l, i == 0) if l.startswith("#!") else l for i, l in enumerate(lines)])
        if fixed != text:
            mtime = stat(f).mtime
            edit(f, lambda _: fixed)
            write(ledger + "/" + sha256(fixed), text)
            touch("-d", "@" + mtime, f)

    if not undo:
        mkdir(ledger)
    par(restore if undo else fix, files, jobs = min(int(njobs), 16))
