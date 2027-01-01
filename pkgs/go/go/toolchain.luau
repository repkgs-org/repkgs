--!strict
local strings = require "@builder/strings"
local lists = require "@builder/lists"
local types = require "@builder/types"

local w = strings.words

type Build = types.Build

local toolchain = {}

function toolchain.build(b: Build)
	local env = b.env
	env.GOROOT_BOOTSTRAP = b.tool("go").parent.parent.text
	env.GOROOT_FINAL = b.out.text
	env.GOCACHE = `{b.build}/go-cache`
	env.GOFLAGS = "-trimpath"
	-- Adds the GNU build-id that the debug split needs
	env.GO_LDFLAGS = "-B gobuildid"
	if b.cache then
		env.GOCACHEPROG = b.tool("gocacheprog").text
	end
	env.CC = "cc"
	env.GOOS = b.platform.osNames.go
	env.GOARCH = b.platform.names.go
	if b.platform.cross then
		env.CC_FOR_TARGET = "cc"
		env.CC = env.CC_FOR_BUILD
	end
	b.run { "sh make.bash", cwd = b.src / "src" }
end

-- When cross compiling, make.bash builds the toolchain for both machines. The target's files are in
-- bin/<os>_<arch>/ and pkg/tool/<os>_<arch>/
local function drop_build_machine(b: Build)
	local target = `{b.platform.osNames.go}_{b.platform.names.go}`
	local bin = b.src / "bin"
	for _, f in lists.concat(bin:children(), (b.src / "pkg/tool"):children()) do
		if f.name ~= target then
			f:remove()
		end
	end
	for _, f in (bin / target):children() do
		f:move(bin / f.name)
	end
	(bin / target):remove()
end

function toolchain.install(b: Build)
	-- Build leftovers. pkg/bootstrap has the bootstrap copy of the dist tool
	for _, dir in { "pkg/obj", "pkg/bootstrap" } do
		(b.src / dir):remove()
	end
	if b.platform.cross then
		drop_build_machine(b)
	end
	b.out:mkdir()
	for _, name in w "bin pkg src lib misc go.env VERSION" do
		(b.src / name):copy(b.out / name)
	end
	-- 40 MB that nothing reads at run time
	for _, dir in (b.out / "src"):dirs "testdata" do
		dir:remove()
	end
end

return toolchain
