--!strict
-- Runs go build and test with modules from fetch.goModules, or from the source's own vendor/ when `go.deps =
-- null`
local core = require "../core"
local lists = require "../lists"
local strings = require "../strings"
local sys_libs = require "../sys_libs"
local types = require "../types"

local when = lists.when

type Build = types.Build
type Options = {
	root: string,
	deps: string?,
	tags: { string },
	ldflags: { string },
	packages: { string },
	testPackages: { string }?,
	skipTests: { string },
	cgo: boolean,
	flags: { string },
}

local go = {}

go.options = {
	tags = { default = {}, doc = "-tags" },
	ldflags = { default = {}, doc = "-ldflags words (-X main.version=…)" },
	packages = { default = { "./..." }, doc = "packages to build" },
	testPackages = { type = "list", doc = "packages to test (null: `packages`)" },
	skipTests = { default = {}, doc = "go test -skip regexes" },
	cgo = { default = true, doc = "CGO_ENABLED and external linking" },
	flags = { default = {}, doc = "extra arguments for go build and go test" },
}

function go.setup(b: Build, o: Options)
	local env = b.env
	env.GOCACHE = `{b.build}/go-cache`
	env.GOPATH = `{b.build}/go`
	env.GOSUMDB = "off"
	env.GOTOOLCHAIN = "local"
	-- compile, asm and link each take a slot from jigd, which limits jobs across the whole host
	local mod = if o.deps then "mod" else "vendor"
	env.GOFLAGS = `-mod={mod} -trimpath -buildvcs=false '-toolexec={b.tool "jig"} slot'`
	env.GOPROXY = if o.deps then `file://{o.deps}` else "off"
	env.CGO_ENABLED = if o.cgo then "1" else "0"
	-- cc already targets the platform, but go must be told
	env.GOOS = b.platform.osNames.go
	env.GOARCH = b.platform.names.go
	sys_libs.check(b, o.root)
end

-- With cgo we link through cc, so that its RUNPATH and interpreter handling applies. Without cgo, go links
-- static binaries itself. `-B gobuildid` adds the GNU build-id that the debug split needs
local function common_args(b: Build, o: Options): { string }
	local tags = lists.unique(lists.concat(o.tags, sys_libs.go_tags(b)))
	local ldflags = lists.concat(
		{ "-B gobuildid" },
		when(o.cgo, "-linkmode=external"),
		when(not b.spec.debug, "-s", "-w"),
		o.ldflags
	)
	return lists.concat(
		when(#tags > 0, `-tags={table.concat(tags, ",")}`),
		{ `-ldflags={table.concat(ldflags, " ")}` },
		o.flags
	)
end

function go.build(b: Build, o: Options)
	local bin = (b.build / "bin"):mkdir()
	-- The trailing slash makes go treat it as a directory
	b.run { "go build -p=? -o ?/ ? ?", b.njobs, bin, common_args(b, o), o.packages }
end

function go.test(b: Build, o: Options)
	local jobs = core.test_jobs(b)
	b.run {
		{ "go", "test", "-p", jobs, "-parallel", jobs, "-vet=off" },
		when(#o.skipTests > 0, "-skip", table.concat(o.skipTests, "|")),
		common_args(b, o),
		o.testPackages or o.packages,
	}
end

-- `bin` names have no .exe
function go.install(b: Build)
	local names: { string } = {}
	for _, f in (b.build / "bin"):children() do
		local bin = strings.cut_end(f.name, b.platform.ext.exe)
		if not b.spec.bin or table.find(b.spec.bin, bin) then
			table.insert(names, f.name)
		end
	end
	core.install_bins(b, b.build / "bin", names)
end

return go
