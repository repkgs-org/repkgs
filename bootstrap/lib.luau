--!strict
-- Shared by the bootstrap recipes, which have clang, llvm-ar, bsdtar and the other tools of the seed on PATH
local lists = require "../builder/lists"
local strings = require "../builder/strings"
local types = require "../builder/types"

type Path = types.Path
type Text = types.Text

-- A host plus the fields that run.luau sets
export type Recipe = types.Host & {
	attrs: any, -- the attributes of the derivation
	out: Path,
	top: Path, -- the writable build directory
}

export type Item = { src: Text, obj: Path, flags: { string }? }

export type Profile = {
	posix: boolean, -- also means that our runtimes get shared libraries
	pic: { string },
	exe: string,
	lld: string,
	ldFlavor: string?,
	ldEmulation: string?,
	bfd: string?,
	dlltoolMachine: string?,
	rt: (name: string) -> string,
}

local lib = {}

-- Copies the unpacked b.attrs.src to <top>/<name>. `only` limits it to these parts
function lib.unpack(b: Recipe, name: string, only: { string }?): Path
	local src, dest = b.path(b.attrs.src):real(), b.top / name
	for _, d in only or { "" } do
		(src / d):copy(dest / d)
	end
	return dest
end

-- Copies matching files to the same relative paths, without the read-only modes of the store
function lib.copy_tree(from: Path, to: Path, globs: types.Globs?)
	for _, f in from:files(globs) do
		local dest = to / f.rel
		dest:write(f:read())
	end
end

function lib.read_list(file: Path): { string }
	return lists.filter(file:lines(), function(line)
		return line ~= ""
	end)
end

-- What a libc (musl, glibc headers or a fetched SDK) tells the later steps, as files in etc/cc/, so that
-- compiler-rt.luau and cc.luau need not know its layout:
--   include-dirs   header directories relative to the libc's output, one per line (compiler-rt.luau)
--   flags          driver flags, where SYSROOT stands for the final sysroot (cc.luau). Without this
--                  file: the ELF default (--sysroot, our libunwind and libc++)
--   cxxflags       extra flags for c++. Without this file: -stdlib=libc++
function lib.cc_facts(out: Path, facts: { [string]: { string } })
	local dir = (out / "etc/cc"):mkdir()
	for name, lines in facts do
		(dir / name):write(table.concat(lines, "\n") .. "\n")
	end
end

function lib.cc_fact(libc: Path, name: string): { string }?
	local file = libc / "etc/cc" / name
	return if file:exists() then lib.read_list(file) else nil
end

-- What the llvm recipes need to know about a binary format and libc. `rt` returns where the clang driver looks
-- for a clang_rt library, relative to the resource dir. `ldFlavor` and `ldEmulation` make a bare `ld` link for
-- the target, because libtool asks `ld --help`
function lib.target_profile(b: Recipe): Profile
	local a = b.attrs
	local cpu, triple = a.cpu, a.clangTarget
	if a.binfmt == "coff" and a.libc == "mingw" then
		local x86 = cpu == "x86_64"
		return {
			posix = false,
			pic = {},
			exe = ".exe",
			lld = "ld.lld",
			ldEmulation = if x86 then "i386pep" else "arm64pe",
			bfd = if x86 then "pe-x86-64" else "pe-aarch64-little",
			dlltoolMachine = if x86 then "i386:x86-64" else "arm64",
			rt = function(name)
				return `lib/windows/libclang_rt.{name}-{cpu}.a`
			end,
		}
	elseif a.binfmt == "coff" then
		return {
			posix = false,
			pic = {},
			exe = ".exe",
			lld = "lld-link",
			ldFlavor = "link",
			rt = function(name)
				return `lib/{triple}/clang_rt.{name}.lib`
			end,
		}
	elseif a.binfmt == "macho" then
		return {
			posix = true,
			pic = { "-fPIC" },
			exe = "",
			lld = "ld64.lld",
			ldFlavor = "darwin",
			rt = function(name)
				return `lib/darwin/libclang_rt.{if name == "builtins" then "" else name .. "_"}osx.a`
			end,
		}
	end
	return {
		posix = true,
		pic = { "-fPIC" },
		exe = "",
		lld = "ld.lld",
		rt = function(name)
			return `lib/{triple}/libclang_rt.{name}.a`
		end,
	}
end

function lib.target(b: Recipe): { string }
	return lists.concat({ `--target={b.attrs.clangTarget}` }, strings.words(b.attrs.flags))
end

-- Flags for clang without a `cc`, for recipes that run before there is one or that build parts of it. No
-- unwinder, because libunwind is built last and plain C does not need it
function lib.ccflags(b: Recipe): { string }
	local sysroot = b.attrs.sysroot
	return lists.concat(lib.target(b), {
		`--sysroot={sysroot}`,
		`-resource-dir={sysroot}/lib/clang`,
		"-rtlib=compiler-rt",
		"-unwindlib=none",
		"-fuse-ld=lld",
	})
end

function lib.objects(sources: { Path }, dir: Path): { Item }
	return lists.map(sources, function(f: Path): Item
		return { src = f, obj = dir / `{f.name}.o` }
	end)
end

-- Compiles in parallel and returns the objects in the order of the items
function lib.compile(b: Recipe, common: { string }, items: { Item }, compiler: string?): { Path }
	for _, it in items do
		it.obj.parent:mkdir()
	end
	-- Logging thousands of command lines helps nobody, and an error shows the full command anyway
	b.trace = false
	local objects = b.par(items, function(it: Item): Path
		b.run { "? ? ? -c ? -o ?", compiler or "clang", common, it.flags or {}, it.src, it.obj }
		return it.obj
	end)
	b.trace = true
	return objects
end

-- The object names go through a file, because libc.a has more than fit on a command line
function lib.archive(b: Recipe, archive: Path, objs: { Path })
	local names = b.path(`{archive}.rsp`)
	names:write(table.concat(lists.map(objs, tostring), "\n"))
	archive:remove()
	b.run { "llvm-ar rcsD ? @?", archive, names }
	names:remove()
end

function lib.stem(name: string): string
	return strings.gsub(name, "%.[^.]*$", "")
end

return lib
