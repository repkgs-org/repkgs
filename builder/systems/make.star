# plain Makefile projects: make [targets] flags, in the source tree, after the project's
# hand-written `make.configureScript` when it has one. autotools.star builds on this
load("../core.star", "project_dir", "test_jobs", "tool")

OPTIONS = {
    "flags": {"default": [], "doc": "arguments for every make invocation (build, test, install)"},
    "configureScript": {"default": "configure", "doc": "hand-written configure script relative to the project, run with --prefix when it exists"},
    "configureFlags": {"default": [], "doc": "extra arguments for make.configureScript"},
    "programs": {"default": [], "doc": "programs the Makefile names without the platform's executable suffix (cc writes lua.exe, `make install` copies lua)"},
    "installFlags": {"default": [], "doc": "arguments for `make install` only"},
    "buildTarget": {"default": [], "doc": "make goals for build (empty: the makefile's default goal)"},
    "testTarget": {"default": ["check"], "doc": "make goals for test"},
    "installTarget": {"default": ["install"], "doc": "make goals for install"},
}

def _setup(c):
    sh = which("bash") or tool("sh")
    setenv(CONFIG_SHELL = sh, SHELL = sh)

def _workdir(c):
    return project_dir(c, "make")

# #!/bin/sh would be the sandbox's. MAKEFLAGS for scripts that compile (cmake's bootstrap)
def _configure(c):
    o = c.options.make
    script = "./" + o.configureScript
    if not exists(script):
        return
    by_sh = re_find("^#! ?/bin/sh", read(script))
    argv = ([getenv("CONFIG_SHELL")] if by_sh else []) + [script, "--prefix=" + c.out] + o.configureFlags
    sh("MAKEFLAGS=-j$n $argv", n = c.njobs)

def _run_build(c, flags, targets):
    sh("make -j$n $targets $flags", n = c.njobs)

# VERBOSE: automake prints test-suite.log on failure
def _run_test(c, flags, targets):
    sh("make -j$n VERBOSE=1 $targets $flags", n = test_jobs(c))

def _run_install(c, flags, targets):
    sh("make $targets $flags")

# For hand-written Makefiles, on every target: PREFIX/prefix, because some compile the prefix in
# before `install` (Darwin install names), and UNAME, because they choose flags by
# `UNAME := $(shell uname)` (xxhash, giflib, zstd, lz4), which must describe the target when cross
# compiling. Placed first so make.flags can override both
def _flags(c):
    uname = ["UNAME=" + c.platform.osNames["uname"]] if c.platform.cross else []
    return ["PREFIX=" + c.out, "prefix=" + c.out] + uname + c.options.make.flags

def _build(c):
    _run_build(c, _flags(c), c.options.make.buildTarget)

def _test(c):
    _run_test(c, _flags(c), c.options.make.testTarget)

# `make.programs`: the suffix-less name exists for the Makefile before the install step, the
# installed copy gets its suffix back after
def _install(c):
    o, exe = c.options.make, c.platform.ext.exe
    programs = o.programs if exe else []
    for p in programs:
        for f in glob("**/" + p + exe):
            cp(f, f.removesuffix(exe))
    _run_install(c, _flags(c) + o.installFlags, o.installTarget)
    for p in programs:
        f = "%s/bin/%s" % (c.out, p)
        if exists(f):
            mv(f, f + exe)

make = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    configure = _configure,
    build = _build,
    test = _test,
    install = _install,
    # for build systems that end in a Makefile
    run_build = _run_build,
    run_test = _run_test,
    run_install = _run_install,
)
