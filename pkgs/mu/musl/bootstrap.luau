--!strict
-- Builds musl with clang alone, following its Makefile. `headersOnly` stops after the headers, which
-- compiler-rt needs before libc.so can be linked
local lib = require "../../../bootstrap/lib"
local lists = require "../../../builder/lists"
local strings = require "../../../builder/strings"
local types = require "../../../builder/types"

local insert = table.insert
local w = strings.words

type Path = types.Path

-- Does the same as tools/mkalltypes.sed
local function mkalltypes(files: { Path }): string
	local function guard(kind: string, name: string, decl: string): string
		return `#if defined(__NEED_{kind}{name}) && !defined(__DEFINED_{kind}{name})\n{decl}\n`
			.. `#define __DEFINED_{kind}{name}\n#endif\n`
	end
	local text = table.concat(lists.map(files, function(f: Path)
		return f:read()
	end))
	local lines = lists.map(strings.lines(text), function(line: string)
		local def, name = line:match "^TYPEDEF (.*) ([^ ]*);$"
		if def and name then
			return guard("", name, `typedef {def} {name};`)
		end
		for _, kind in { "struct", "union" } do
			name, def = line:match(`^{kind:upper()} +([^ ]*) (.*);$`)
			if def and name then
				return guard(kind .. "_", name, `{kind} {name} {def};`)
			end
		end
		return line
	end)
	return table.concat(lines, "\n") .. "\n"
end

local function headers(src: Path, inc: Path, arch: string)
	lib.copy_tree(src / "include", inc, "*.h")
	lib.copy_tree(src / "arch/generic/bits", inc / "bits", "*.h")
	lib.copy_tree(src / "arch" / arch / "bits", inc / "bits", "*.h");
	(inc / "bits/alltypes.h"):write(
		mkalltypes { src / "arch" / arch / "bits/alltypes.h.in", src / "include/alltypes.h.in" }
	)
	local syscalls = src / "arch" / arch / "bits/syscall.h.in"
	local named = lists.filter(syscalls:lines(), function(line: string)
		return strings.has(line, "__NR_")
	end)
	local names = lists.map(named, function(line: string)
		return strings.gsub(line, "__NR_", "SYS_", 1)
	end);
	(inc / "bits/syscall.h"):write(`{syscalls:read()}{table.concat(names, "\n")}\n`)
end

-- As in the Makefile, <dir>/<cpu>/*.[csS] replaces the file with the same stem in <dir>
local function sources(src: Path, arch: string): { Path }
	local dirs = lists.filter((src / "src"):children(), function(d: Path)
		return d.kind == "dir"
	end)
	dirs = lists.concat(dirs, { src / "src/malloc/mallocng", src / "crt", src / "ldso" })
	local generic: { Path }, specific: { Path } = {}, {}
	local replaced: { [string]: boolean } = {}
	for _, d in dirs do
		generic = lists.concat(generic, d:glob "*.c")
		for _, f in d:glob(`{arch}/*.\{c,s,S}`) do
			insert(specific, f)
			replaced[(d / lib.stem(f.name)).text] = true
		end
	end
	local all: { Path } = lists.concat(
		lists.filter(generic, function(f: Path)
			return not replaced[lib.stem(f.text)]
		end),
		specific
	)
	table.sort(all, function(x: Path, y: Path)
		return x.text < y.text
	end)
	return all
end

local O3 = w "internal malloc string"
local NO_BUILTIN = w "memcpy memmove memcmp memset"
local NO_SSP = w "__libc_start_main __init_tls __stack_chk_fail __set_thread_area memset memcpy"

-- Follows OPTIMIZE_GLOBS, MEMOPS, NOSSP and CRT in the Makefile. `kind` is src, crt or ldso
local function file_flags(rel: string, kind: string): { string }
	local stem = lib.stem(strings.basename(rel))
	local subdir = rel:split("/")[2]
	local flags: { string } = {}
	if table.find(O3, subdir) then
		insert(flags, "-O3")
	end
	if table.find(NO_BUILTIN, stem) then
		insert(flags, "-fno-builtin")
	end
	if kind == "crt" then
		insert(flags, "-DCRT")
	end
	if kind ~= "src" or table.find(NO_SSP, stem) then
		insert(flags, "-fno-stack-protector")
	end
	if stem == "Scrt1" or stem == "rcrt1" then
		insert(flags, "-fPIC")
	end
	return flags
end

return function(b: lib.Recipe)
	local a, out = b.attrs, b.out
	local arch: string = a.cpu
	local src = lib.unpack(b, "musl")
	local obj = b.top / "obj"
	headers(src, out / "include", arch)
	lib.cc_facts(out, { ["include-dirs"] = { "include" } })
	if a.headersOnly then
		return
	end
	local version = string.match((src / "VERSION"):read(), "^%s*(.-)%s*$")
	local internal = (obj / "src/internal"):mkdir();
	(internal / "version.h"):write(`#define VERSION "{version}"\n`)

	-- The flags that musl's configure picks for clang. -nostdinc, because musl has its own stdarg.h and
	-- stddef.h
	local language = w [[
		-std=c99 -nostdinc -ffreestanding -fexcess-precision=standard -frounding-math -fno-strict-aliasing
		-Wa,--noexecstack -D_XOPEN_SOURCE=700
	]]
	-- stylua: ignore
	local includes = {
		`-I{src}/arch/{arch}`, `-I{src}/arch/generic`, `-I{internal}`, `-I{src}/src/include`,
		`-I{src}/src/internal`, `-I{out}/include`,
	}
	local options = w [[
		-O2 -pipe -fomit-frame-pointer -fno-unwind-tables -fno-asynchronous-unwind-tables
		-ffunction-sections -fdata-sections -fPIC -w -Qunused-arguments
		-Werror=implicit-function-declaration -Werror=implicit-int -Werror=pointer-sign
		-Werror=pointer-arith -Werror=int-conversion -Werror=incompatible-pointer-types
	]]
	local common = lists.concat(lib.target(b), language, includes, options)
	local items: { [string]: { lib.Item } } = { src = {}, crt = {}, ldso = {} }
	for _, f in sources(src, arch) do
		local rel = f:from(src)
		local kind = rel:split("/")[1]
		insert(items[kind], {
			src = f,
			obj = if kind == "crt" then out / "lib" / (lib.stem(f.name) .. ".o") else obj / (rel .. ".o"),
			flags = file_flags(rel, kind),
		})
	end
	b.log("musl", `{#items.src} libc sources, {b.njobs} jobs`)
	-- Everything is -fPIC, so libc.a and libc.so share their objects. The Makefile compiles twice to get a
	-- static library without PIC
	local objs = lib.compile(b, common, items.src)
	local ldso = lib.compile(b, common, items.ldso)
	lib.compile(b, common, items.crt)

	lib.archive(b, out / "lib/libc.a", objs)
	-- Empty archives for programs that link these by name
	for _, n in w "m rt pthread crypt util xnet resolv dl" do
		b.run { "llvm-ar rcD ?", out / `lib/lib{n}.a` }
	end
	local names = obj / "libc.so.rsp"
	names:write(table.concat(lists.map(lists.concat(objs, ldso), tostring), "\n"))
	-- stylua: ignore
	b.run {
		"clang", lib.target(b), w [[
			-fuse-ld=lld -nostdlib -shared -Wl,-e,_dlstart -Wl,--sort-section,alignment -Wl,--sort-common
			-Wl,--gc-sections -Wl,--hash-style=both -Wl,--no-undefined -Wl,--exclude-libs=ALL
		]], `-Wl,--dynamic-list={src}/dynamic.list`,
		"-o", out / "lib/libc.so", `@{names}`,
		`{a["compiler-rt"]}/lib/{a.clangTarget}/libclang_rt.builtins.a`,
	}
	local interp = out / `lib/ld-musl-{arch}.so.1`
	interp:link "libc.so"
	b.log("musl", `{#(out / "lib"):children()} files in lib/`)
end
