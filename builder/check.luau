--!strict
-- luau-host check.luau BUILDER TEST.luau: runs one test of tests/check.nix. TEST returns a function that gets
-- the host and a `Check`, and fails by raising an error
local host = require "./host"
local strings = require "./strings"
local types = require "./types"

type Build = types.Build
type Path = types.Path

export type Check = {
	pkg: Path, -- the package under test, if any
	debug: Path,
	fixtures: Path, -- directory of the test

	-- `what` describes the expectation
	ok: (what: string, holds: boolean) -> (),
	eq: (what: string, got: any, want: any) -> (), -- compares tables by their JSON
	fails: (what: string, message: string, f: () -> ()) -> (), -- the error must contain `message`
	has_section: (file: string, section: string) -> boolean, -- `file` is relative to pkg
	-- Checks the debug split: .symtab is kept, and the DWARF is in a .debug file named by build-id
	has_debug: (file: string) -> (),
}
export type Test = (b: Build, t: Check) -> ()

local function check(b: Build): Check
	local t: Check = {} :: any
	for _, name in { "pkg", "debug", "fixtures" } do
		if b.env[name] then
			(t :: any)[name] = b.path(b.env[name])
		end
	end

	function t.ok(what: string, holds: boolean)
		if not holds then
			error(`FAIL: {what}`, 0)
		end
	end
	function t.eq(what: string, got: any, want: any)
		local a, z = b.json.encode(got), b.json.encode(want)
		t.ok(`{what}: got {a}, want {z}`, a == z)
	end
	function t.fails(what: string, message: string, f: () -> ())
		local ok, got = pcall(f)
		t.ok(`{what}: no failure, want {message}`, not ok)
		t.ok(`{what}: got "{got}", want {message}`, strings.has(tostring(got), message))
	end

	local function sections(file: Path): string
		return b.output { "llvm-readelf", "-S", file }
	end
	function t.has_section(file: string, section: string): boolean
		return strings.has(sections(t.pkg / file), section)
	end
	function t.has_debug(file: string)
		local id = string.match(b.output { "llvm-readelf", "-n", t.pkg / file }, "Build ID: (%x+)")
		t.ok(`{file} has a build-id`, id ~= nil)
		t.ok(`{file}: DWARF moved out`, not t.has_section(file, ".debug_info"))
		t.ok(`{file} keeps .symtab`, t.has_section(file, ".symtab"))
		local name = `{string.sub(id :: string, 1, 2)}/{string.sub(id :: string, 3)}.debug`
		local split = t.debug / "lib/debug/.build-id" / name
		t.ok(`{file} has its .debug with DWARF`, split:exists() and strings.has(sections(split), ".debug_info"))
	end
	return t
end

return function(raw: any, args: { string })
	local b = host(raw) :: any
	b.builder = b.path(args[1])
	b.top = b.cwd
	b.deps, b.dependencies, b.build_dependencies, b.roots = {}, {}, {}, {}
	b.spec = { name = "test", version = "1" }
	local file = b.path(args[2])
	local test = b.load(file:read(), `{file.parent.name}/{file.name}`, {})() :: Test
	test(b, check(b))
	b.path(b.env.out):mkdir()
end
