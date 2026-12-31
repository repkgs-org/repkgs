load("../core.star", "install_bins", "project_dir", "test_jobs", "tool", "uniq")
load("../sys-libs.star", "go_tags", sys_check = "check")

# go build/test/install, modules from a GOPROXY=file:// tree (fetch.goModules, `go.deps`) or,
# with `go.deps = null`, the source's own vendor/.
OPTIONS = {
    "tags": {"default": [], "doc": "-tags"},
    "ldflags": {"default": [], "doc": "-ldflags words (-X main.version=…)"},
    "packages": {"default": ["./..."], "doc": "packages to build"},
    "testPackages": {"default": None, "type": "list", "doc": "packages to test (null: `packages`)"},
    "skipTests": {"default": [], "doc": "go test -skip regexes"},
    "cgo": {"default": True, "doc": "CGO_ENABLED and external linking"},
    "flags": {"default": [], "doc": "extra arguments for go build and go test"},
}

# offline module resolution, cgo per `go.cgo`
def _setup(c):
    o = c.options.go
    setenv(
        GOCACHE = c.build + "/go-cache",
        GOPATH = c.build + "/go",
        GOSUMDB = "off",
        GOTOOLCHAIN = "local",
        # compile/asm/link take a host-wide jigd slot like cc and rustc do (jig slot)
        GOFLAGS = "-mod=%s -trimpath -buildvcs=false '-toolexec=%s slot'" % ("mod" if o.deps != None else "vendor", tool("jig")),
        GOPROXY = "file://" + o.deps if o.deps != None else "off",
        CGO_ENABLED = "1" if o.cgo else "0",
        # cross: cc already targets the platform, go needs GOARCH; build-machine helpers use CC_FOR_BUILD
        GOOS = c.platform.osNames["go"],
        GOARCH = c.platform.names["go"],
    )
    sys_check(project_dir(c, "go"), c.spec["sys"])

def _workdir(c):
    return project_dir(c, "go")

# cgo builds link through cc so RUNPATH/interp policy and fixup apply (cgo=false: static, internal linker).
# cgo modules whose library is among the dependencies get their "use the system one" tags (sys-libs.star).
# -B gobuildid: a GNU build-id for finish.star's debug split
def _common_args(c):
    o = c.options.go
    tags = uniq(o.tags + go_tags(c.deps))
    ld = ["-B gobuildid"] + (["-linkmode=external"] if o.cgo else []) + ([] if c.spec["debug"] else ["-s", "-w"]) + o.ldflags
    return (["-tags=" + ",".join(tags)] if tags else []) + ["-ldflags=" + " ".join(ld)] + o.flags

# go build `go.packages` into the build dir (external linker = cc)
def _build(c):
    mkdir(c.build + "/bin")
    sh(
        "go build -p=$n -o $dir $common $packages",
        n = c.njobs,
        dir = c.build + "/bin/",
        common = _common_args(c),
        packages = c.options.go.packages,
    )

# go test (`go.testPackages`, default `go.packages`), tests.parallel as -p/-parallel, go.skipTests as -skip
def _test(c):
    o = c.options.go
    skip = ["-skip", "|".join(o.skipTests)] if o.skipTests else []
    packages = o.testPackages if o.testPackages != None else o.packages
    sh("go test -p $n -parallel $n -vet=off $skip $common $packages", n = test_jobs(c), common = _common_args(c))

# the executables go built -> $out/bin (those in `bin` when the spec names some)
def _install(c):
    built = [f.rpartition("/")[2] for f in glob(c.build + "/bin/*")]
    bins = c.spec.get("bin")
    install_bins(c, c.build + "/bin", *[b for b in built if bins == None or b in bins])

go = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    build = _build,
    test = _test,
    install = _install,
)
