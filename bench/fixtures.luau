--!strict
-- Synthetic inputs for the benchmarks
local lists = require "../builder/lists"
local strings = require "../builder/strings"
local types = require "../builder/types"

local insert = table.insert

type Build = types.Build
type Path = types.Path

local fixtures = {}

local function each<A>(n: number, f: (number) -> A): { A }
	local out = {}
	for i = 1, n do
		out[i] = f(i - 1)
	end
	return out
end

local function store_name(c: string, name: string): string
	return `{string.rep(c, 32)}-{name}`
end

-- A nested tree with 3000 files. Every 25th is an executable env script, and a few executables have 2 MiB
function fixtures.source_tree(dir: Path): Path
	local scripts: { Path } = {}
	for i = 0, 2999 do
		local f = dir / `d{i % 40}/s{i % 7}/f{i}.txt`
		if i % 25 == 0 then
			f:write "#!/usr/bin/env python3\nprint('hi')\n"
		elseif i % 500 == 1 then
			f:write(string.rep("x", 2 ^ 21))
		else
			f:write(`line {i}\n`)
			continue
		end
		insert(scripts, f)
	end
	for _, f in scripts do
		f:make_executable()
	end
	return dir
end

-- 60 fake store paths with libraries and exports.json, each propagating the next two
function fixtures.dep_store(b: Build, store: Path): { Path }
	local n = 60
	local function root(i: number): Path
		return store / store_name(string.char(97 + i % 26), `dep{i}`)
	end
	return each(n, function(i)
		local p = root(i)
		for _, d in { "include", "lib/pkgconfig", `lib/cmake/Dep{i}`, "share/aclocal", "nix-support" } do
			(p / d):mkdir()
		end
		for _, l in { "a", "b", "c" } do
			(p / `lib/lib{l}{i}.so`):write ""
		end
		(p / `lib/pkgconfig/dep{i}.pc`):write "";
		(p / `lib/cmake/Dep{i}/Dep{i}Config.cmake`):write ""
		local propagate: { string } = {}
		for j = i + 1, math.min(i + 2, n - 1) do
			insert(propagate, root(j).text)
		end
		local env = b.json.object { { `DEP{i}_HOME`, "{root}/share" } };
		(p / "nix-support/exports.json"):write(
			b.json.encode(b.json.object({ { "env", env }, { "propagate", propagate } } :: { { any } }))
		)
		return p
	end)
end

function fixtures.cargo_lock(n: number): string
	local crates = each(n, function(i): string
		return `[[package]]\nname = "crate{i}"\nversion = "1.{i}.0"\n`
			.. 'source = "registry+https://github.com/rust-lang/crates.io-index"\n'
			.. `checksum = "{string.rep(tostring(i % 10), 64)}"\n`
	end)
	return "version = 4\n\n" .. table.concat(crates, "\n")
end

-- Returns a go.sum and the matching entries of locks/go.toml
function fixtures.go_sum(b: Build, n: number): (string, any)
	local sri = "sha256-47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
	local entry = b.json.object { { "mod", sri }, { "zip", sri } }
	local locks: { { any } } = {}
	local sum = each(n, function(i): string
		local path, version = `github.com/Org{i % 50}/mod{i}`, `v1.{i}.0`
		insert(locks, { `{path}@{version}`, entry } :: { any })
		return `{path} {version} h1:xxx=\n{path} {version}/go.mod h1:yyy=\n`
	end)
	return table.concat(sum), b.json.object { { "go", b.json.object(locks) } }
end

local MARKERS = {
	"python_full_version >= '3.9'",
	"sys_platform == 'win32'",
	"python_full_version < '3.11' and platform_machine != 'wasm32'",
	"(sys_platform == 'darwin' or sys_platform == 'linux') and python_version >= '3.8'",
	"implementation_name == 'pypy'",
}

-- A third of the dependencies have a marker
function fixtures.uv_lock(n: number): string
	local function files(name: string): string
		local base = `https://files.pythonhosted.org/{name}`
		local wheels = lists.map(
			{ "py3-none-any", "cp313-cp313-manylinux_2_17_x86_64", "cp313-cp313-win_amd64" },
			function(tag)
				return `\{ url = "{base}-{tag}.whl", hash = "sha256:{string.rep("b", 64)}" }`
			end
		)
		return `sdist = \{ url = "{base}.tar.gz", hash = "sha256:{string.rep("a", 64)}" }\nwheels = [{table.concat(
			wheels,
			", "
		)}]\n`
	end
	local packages = each(n, function(i): string
		local dependencies: { string } = {}
		for k, j in { i + 1, i + 2, i * 2 + 3 } do
			if j < n then
				local at = i + k - 1
				local marker = if at % 3 == 0 then `, marker = "{MARKERS[at % #MARKERS + 1]}"` else ""
				insert(dependencies, `\{ name = "pkg{j}"{marker} }`)
			end
		end
		return `[[package]]\nname = "pkg{i}"\nversion = "{i}.0.1"\nsource = \{ registry = "https://pypi.org/simple" }\n`
			.. `dependencies = [{table.concat(dependencies, ", ")}]\n{files(`pkg{i}-{i}.0.1`)}`
	end)
	return 'version = 1\nrequires-python = ">=3.12"\n\n[[package]]\nname = "project"\nversion = "0"\n'
		.. 'source = { editable = "." }\ndependencies = [{ name = "pkg0" }, { name = "pkg1" }]\n\n'
		.. table.concat(packages, "\n")
end

-- A log of 20000 jig runs, for builder/finish.luau
function fixtures.jig_log(file: Path)
	local outcomes = { "cached", "cached", "cached", "cached", "compiled", "uncacheable", "cached", "query" }
	file:write(table.concat(
		each(20000, function(i): string
			return `cc\t{outcomes[i % #outcomes + 1]}\t/build/source/f{i}.c new-key\t12`
		end),
		"\n"
	) .. "\n")
end

-- The package note that marks a file as linked by jig. debug.luau does not split files without it
local JIG_NOTE = [[
__asm__(".section .note.package,\"a\",@note\n.p2align 2\n.long 4, 4, 0xcafe1a7e\n.asciz \"FDO\"\n.long 0\n.previous");
]]

-- A prefix like that of an installed library with tools: 120 ELF files with DWARF and a build-id, an archive,
-- headers, python files, man pages, .la files and links. Needs clang on b.env.PATH
function fixtures.output(b: Build, out: Path): Path
	local dirs = strings.words [[
		bin lib/pkgconfig lib/python3/site-packages/pkg lib/cmake/Fix include/pkg share/man/man1 share/doc/pkg
	]]
	for _, d in dirs do
		(out / d):mkdir()
	end
	local source, object = b.top / "fixture.c", b.top / "fixture.o"
	-- Some DWARF, so that objcopy has work to do
	local structs = each(200, function(i): string
		return `struct s{i} \{ int a[{i + 1}]; double b; }; int f{i}(struct s{i} *p) \{ return p->a[0] + {i}; }`
	end)
	source:write(table.concat(structs, "\n") .. "\nint entry(void) { return 0; }\n" .. JIG_NOTE)
	b.run { "clang -g -O0 -fPIC -c ? -o ?", source, object }
	b.run { "llvm-ar rc ? ?", out / "lib/libfix.a", object }
	-- A symbol of its own gives each file a different build-id
	b.par(
		each(120, function(i): number
			return i
		end),
		function(i: number)
			local to = out / (if i % 3 == 0 then "bin" else "lib") / `elf{i}.so`
			b.run { "clang -shared -nostdlib -Wl,--build-id=sha1 -Wl,--defsym=id?=entry ? -o ?", i, object, to }
		end
	)
	local python = b.store / store_name("p", "python3") / "bin/python3"
	for i = 0, 2999 do
		local kinds: { { string } } = {
			{ `lib/python3/site-packages/pkg/m{i}.py`, `#!{python}\nprint({i})\n` },
			{ `include/pkg/h{i}.h`, `#define X{i} {i}\n` },
			{ `share/man/man1/t{i}.1`, `.TH t{i} 1\n` },
			{ `share/doc/pkg/d{i}.txt`, `doc {i}\n` },
			{ `lib/python3/site-packages/pkg/d{i}.dat`, `data {i}\n` },
			{ `lib/l{i}.la`, "# libtool\n" },
		}
		local file = kinds[i % #kinds + 1];
		(out / file[1]):write(file[2])
	end
	local pages = each(20, function(i): string
		return `{out}/share/man/man1/t{2 + 6 * i}.1`
	end)
	b.run { "gzip", "-n", pages }
	for i = 0, 59 do
		(out / `lib/link{i}.so`):link(out / `lib/elf{1 + 3 * (i % 30)}.so`)
	end
	-- 6 .pc files that require each other and 10 dependencies, and a cmake config with 8 dependencies
	for i = 0, 5 do
		local requires = `Requires: fix{(i + 1) % 6}, dep{i} >= 1.0 dep{40 + i}\nRequires.private: zlib\n`
		(out / `lib/pkgconfig/fix{i}.pc`):write(`Name: fix{i}\nprefix={out}\n{requires}`)
	end
	local found = each(8, function(i): string
		return `find_dependency(Dep{i * 5})`
	end);
	(out / "lib/cmake/Fix/FixConfig.cmake"):write(table.concat(found, "\n") .. "\nfind_dependency(Threads)\n")
	return out
end

return fixtures
