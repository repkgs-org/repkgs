--!strict
-- Builds compiler-rt without cmake, from source lists that update.luau writes (builtins-*.txt). The output is
-- laid out as a clang resource directory, so -resource-dir works
local lib = require "../../../bootstrap/lib"
local lists = require "../../../builder/lists"
local strings = require "../../../builder/strings"
local types = require "../../../builder/types"
local w, when = strings.words, lists.when

type Path = types.Path

-- Only the headers of the libc exist at this point, because libc itself links against compiler-rt. The libc
-- names its header directories in etc/cc/include-dirs (cc_facts in bootstrap/lib.luau)
local function libc_includes(b: lib.Recipe): { string }
	local a = b.attrs
	local libc = b.path(a.libcHeaders)
	local out = { "-nostdlibinc" }
	for _, d in assert(lib.cc_fact(libc, "include-dirs"), `{libc}: no etc/cc/include-dirs`) do
		out = lists.concat(out, { "-isystem", `{libc}/{d}` })
	end
	if a.linuxHeaders then
		out = lists.concat(out, { "-isystem", `{a.linuxHeaders}/include` })
	end
	-- The overlay makes header names case insensitive for windows-sdk. Its path is relative to the libc's
	-- current location
	local flags = lib.cc_fact(libc, "flags") or {}
	for i, flag in flags do
		if flag == "-ivfsoverlay" then
			out = lists.concat(out, { flag, strings.replace(flags[i + 1], "SYSROOT", libc) })
		end
	end
	return out
end

-- "@lse/outline_atomic_<op><size>_<model>.S" means aarch64/lse.S compiled with these defines. cmake creates
-- links instead
local function builtin_item(src: Path, obj: Path, name: string): lib.Item
	local op, size, model = name:match "^@lse/outline_atomic_(%l+)(%d+)_(%d)%.S$"
	if op then
		return {
			src = src / "aarch64/lse.S",
			obj = obj / (name .. ".o"),
			flags = { `-DL_{op}`, `-DSIZE={size}`, `-DMODEL={model}` },
		}
	end
	local cpp = strings.ends(name, ".cpp")
	return {
		src = src / name,
		obj = obj / (name .. ".o"),
		flags = if cpp then w "-std=c++17 -fno-exceptions -fno-rtti -nostdinc++" else { "-std=gnu11" },
	}
end

-- vcruntime and libSystem bring their own crtbegin and crtend. The GCC names are needed because glibc's
-- Makeconfig links them even when configure found compiler-rt
local function elf_extras(b: lib.Recipe, builtins: Path, common: { string })
	local dir = b.out / "lib" / b.attrs.clangTarget
	local flags = { "-DCRT_HAS_INITFINI_ARRAY", "-DEH_USE_FRAME_REGISTRY" }
	lib.compile(b, common, {
		{ src = builtins / "crtbegin.c", obj = dir / "clang_rt.crtbegin.o", flags = flags },
		{ src = builtins / "crtend.c", obj = dir / "clang_rt.crtend.o", flags = flags },
	})
	for _, n in w "crtbegin.o crtbeginS.o crtbeginT.o" do
		(dir / n):link "clang_rt.crtbegin.o"
	end
	for _, n in { "crtend.o", "crtendS.o" } do
		(dir / n):link "clang_rt.crtend.o"
	end
end

-- The runtime for -coverage and -fprofile-instr-generate. On ELF it needs kernel headers for mmap flags, which
-- stage0 does not have
local function profile_runtime(b: lib.Recipe, src: Path)
	local a, p = b.attrs, lib.target_profile(b)
	if a.binfmt == "elf" and not a.linuxHeaders then
		return
	end
	local dir = src / "compiler-rt/lib/profile"
	-- ROCm is a separate library that needs parts of the sanitizers. WindowsMMap implements mmap for win32
	local sources = lists.filter(dir:glob "*.{c,cpp}", function(f: Path)
		return not strings.has(f.name, "ROCm") and (a.binfmt == "coff" or not strings.starts(f.name, "WindowsMMap"))
	end)
	local has = w "-DCOMPILER_RT_HAS_FCNTL_LCK=1 -DCOMPILER_RT_HAS_FLOCK=1 -DCOMPILER_RT_HAS_UNAME=1"
	local flags = lists.concat(
		lib.target(b),
		libc_includes(b),
		{ "-O2", "-nostdinc++", "-w", `-I{src}/compiler-rt/include`, `-I{dir}`, "-DCOMPILER_RT_HAS_ATOMICS=1" },
		p.pic,
		if p.posix then has else {}
	)
	lib.archive(b, b.out / p.rt "profile", lib.compile(b, flags, lib.objects(sources, b.top / "obj/profile")))
end

return function(b: lib.Recipe)
	local a, p = b.attrs, lib.target_profile(b)
	local src = lib.unpack(b, "llvm", { "compiler-rt", "third-party/siphash" })
	local builtins = src / "compiler-rt/lib/builtins"

	-- cmake probes for _Float16, which clang does not support on ppc
	local float16 = when(a.cpu ~= "powerpc64le", "-DCOMPILER_RT_HAS_FLOAT16")
	local lse = when(a.cpu == "aarch64", "-DENABLE_BAREMETAL_AARCH64_FMV", "-DHAS_ASM_LSE")
	local options = w [[
		-O2 -fno-builtin -fno-lto -fvisibility=hidden -fomit-frame-pointer -ffreestanding -DVISIBILITY_HIDDEN
	]]
	local includes = { `-I{builtins}`, `-I{src}/third-party/siphash/include` }
	local common = lists.concat(lib.target(b), libc_includes(b), p.pic, float16, lse, options, includes)

	local items = lists.map(lib.read_list(b.path(a.list)), function(name)
		return builtin_item(builtins, b.top / "obj", name)
	end)
	b.log("builtins", `{a.cpu}: {#items} objects`)
	local archive = b.out / p.rt "builtins"
	archive.parent:mkdir()
	lib.archive(b, archive, lib.compile(b, common, items))

	-- A resource directory also contains clang's own headers
	lib.copy_tree(b.path(b.output "clang --print-resource-dir") / "include", b.out / "include")
	if a.binfmt == "elf" then
		elf_extras(b, builtins, common)
	end
	profile_runtime(b, src)
end
