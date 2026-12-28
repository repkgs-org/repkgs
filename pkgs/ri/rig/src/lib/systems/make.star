# Port of builder/systems/make.nu. `c` is the build: c.out, c.src, c.njobs, c.platform, c.options.
OPTIONS = dict(
    flags=dict(
        default=[], doc="arguments for every make invocation (build, test, install)"
    ),
    configureScript=dict(
        default="configure",
        doc="hand-written configure script, run with --prefix when it exists",
    ),
    configureFlags=dict(default=[], doc="extra arguments for make.configureScript"),
    programs=dict(
        default=[],
        doc="programs the Makefile names without the platform's executable suffix",
    ),
    installFlags=dict(default=[], doc="arguments for `make install` only"),
    buildTarget=dict(
        default=[], doc="make goals for build (empty: the makefile's default goal)"
    ),
    testTarget=dict(default=["check"], doc="make goals for test"),
    installTarget=dict(default=["install"], doc="make goals for install"),
)


def setup(c):
    shell = which("bash") or which("sh")
    setenv(CONFIG_SHELL=shell, SHELL=shell)


# #!/bin/sh would be the sandbox's. MAKEFLAGS for scripts that compile (cmake's bootstrap)
def configure(c):
    o = c.options.make
    script = "./" + o.configureScript
    if not exists(script):
        return
    shell = [getenv("CONFIG_SHELL")] if re_find("^#! ?/bin/sh", read(script)) else []
    sh(
        'MAKEFLAGS=-j"$n" "$@"',
        n=c.njobs,
        *(shell + [script, "--prefix=" + c.out] + o.configureFlags),
    )


# PREFIX/prefix, because some compile the prefix in before `install`, and UNAME, because they
# choose flags by `UNAME := $(shell uname)`. First, so that make.flags can override both
def flags(c):
    uname = ["UNAME=" + c.platform.uname] if c.platform.cross else []
    return ["PREFIX=" + c.out, "prefix=" + c.out] + uname + c.options.make.flags


def build(c):
    sh('make -j"$n" "$@"', n=c.njobs, *(c.options.make.buildTarget + flags(c)))


# VERBOSE: automake prints test-suite.log on failure
def test(c):
    sh(
        'make -j"$n" VERBOSE=1 "$@"',
        n=c.test_jobs,
        *(c.options.make.testTarget + flags(c)),
    )


# the name without suffix exists for the Makefile before, the installed copy gets it back after
def install(c):
    o = c.options.make
    exe = c.platform.exe
    if exe:
        for f in [f for p in o.programs for f in glob("**/" + p + exe)]:
            sh('cp "$f" "$to"', f=f, to=f.removesuffix(exe))
    sh('make "$@"', *(o.installTarget + flags(c) + o.installFlags))
    if exe:
        for f in [c.out + "/bin/" + p for p in o.programs]:
            if exists(f):
                sh('mv "$f" "$f$exe"', f=f, exe=exe)
