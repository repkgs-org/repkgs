--!strict
-- Builds libunwind, libc++abi, libc++ and libc++experimental without cmake. Sources, flags and __config_site
-- match what cmake would use for our platforms
local lib = require "../../../bootstrap/lib"
local lists = require "../../../builder/lists"
local strings = require "../../../builder/strings"
local types = require "../../../builder/types"
local w, when = strings.words, lists.when

type Path = types.Path

-- posix_flags: name the libraries that a posix build links automatically
-- below: libraries to include in the static archive, so that `-static -lc++` needs no -lc++abi -lunwind.
-- Upstream calls this LIBCXX{,ABI}_STATICALLY_LINK_UNWINDER_IN_STATIC_LIBRARY
-- links: what the shared library links against. Without it, only a static library is built
-- dll: whether to build a DLL on Windows. There libc++abi is part of the libc++ DLL
-- skip_windows: the time zone database sources
type Library = {
	name: string,
	dir: string,
	glob: string,
	skip: { string },
	std: string,
	flags: { string },
	posix_flags: { string },
	below: { string },
	links: { string }?,
	dll: boolean,
	extra: { string }?,
	glob_windows: string?,
	skip_windows: { string }?,
}

-- stylua: ignore
local LIBRARIES: { Library } = {
	-- glibc loads libunwind.so.1 with dlopen and expects __gcc_personality_v0 in it (glibc-unwind-origin.patch)
	{
		name = "unwind", dir = "libunwind/src", glob = "*.{cpp,c,S}", skip = { "Unwind_AIXExtras.cpp" }, std = "c++17",
		extra = { "compiler-rt/lib/builtins/gcc_personality_v0.c" }, below = {}, links = { "-lc" }, dll = true,
		flags = w "-D_LIBUNWIND_IS_NATIVE_ONLY -fno-exceptions -fno-rtti -fstrict-aliasing",
		posix_flags = { "-D_LIBUNWIND_LINK_DL_LIB", "-D_LIBUNWIND_LINK_PTHREAD_LIB" },
	},
	-- cmake would also pass -DHAVE___CXA_THREAD_ATEXIT_IMPL, because COMPILER_WORKS=ON fools its probe. musl
	-- lacks that symbol, and libc++abi's fallback also works on glibc. cxa_noexception.cpp stands in for
	-- cxa_exception and cxa_personality in builds with -fno-exceptions
	{
		name = "c++abi", dir = "libcxxabi/src", glob = "*.cpp", skip = { "cxa_noexception.cpp" }, std = "c++26",
		below = { "unwind" }, links = { "-lunwind", "-lc" }, dll = false,
		flags = w [[
			-D_LIBCPP_BUILDING_LIBRARY -D_LIBCXXABI_BUILDING_LIBRARY -DLIBCXX_BUILDING_LIBCXXABI
			-fstrict-aliasing -fsized-deallocation -Ilibcxx/src
		]],
		posix_flags = { "-D_LIBCXXABI_LINK_PTHREAD_LIB" },
	},
	-- libc++abi already has the code of new.cpp (stdlib_new_delete.cpp), and compiler-rt has the int128
	-- builtins. libdispatch is Apple's
	{
		name = "c++", dir = "libcxx/src", glob = "{*,filesystem/*,ryu/*,pstl/*}.cpp", glob_windows = "support/win32/*.cpp",
		skip = w "new.cpp filesystem/int128_builtins.cpp pstl/libdispatch.cpp", std = "c++26",
		below = { "unwind", "c++abi" }, links = w "-lc++abi -lunwind -lc", dll = true,
		flags = w [[
			-D_LIBCPP_BUILDING_LIBRARY -D_LIBCPP_LINK_RT_LIB -D_LIBCPP_REMOVE_TRANSITIVE_INCLUDES
			-DLIBCXX_BUILDING_LIBCXXABI -DLIBC_NAMESPACE=__llvm_libc_common_utils -fvisibility=hidden
			-faligned-allocation -fsized-deallocation -Ilibcxx/src -Ilibc
		]],
		posix_flags = { "-D_LIBCPP_LINK_PTHREAD_LIB" },
	},
	{
		name = "c++experimental", dir = "libcxx/src/experimental", glob = "*.cpp", skip = {}, std = "c++26",
		skip_windows = w "chrono_exception.cpp time_zone.cpp tzdb.cpp tzdb_list.cpp",
		below = {}, dll = false,
		flags = w [[
			-D_LIBCPP_BUILDING_LIBRARY -D_LIBCPP_LINK_RT_LIB -D_LIBCPP_REMOVE_TRANSITIVE_INCLUDES
			-DLIBCXX_BUILDING_LIBCXXABI -D_LIBCPP_ENABLE_EXPERIMENTAL -fvisibility=hidden -faligned-allocation
			-fsized-deallocation
		]],
		posix_flags = { "-D_LIBCPP_LINK_PTHREAD_LIB" },
	},
}

-- config_site.h is a filled in copy of libcxx/include/__config_site.in. It selects the stable ABI v1, threads
-- (libc++ detects the API), and the "fast" hardening mode (4) with assertions that follow it (2). Those numbers
-- come from libcxx/CMakeLists.txt
local function config_site(b: lib.Recipe): string
	local text = b.path(b.attrs.config_site):read()
	text = strings.replace(text, "@musl@", if b.attrs.libc == "musl" then "1" else "0")
	return strings.replace(text, "@tzdb@", if b.attrs.os == "windows" then "0" else "1")
end

-- Produces the same include/ as `ninja install`
local function install_headers(b: lib.Recipe, src: Path, inc: Path)
	local v1 = inc / "c++/v1"
	(src / "libcxx/include"):copy(v1)
	for _, n in w "CMakeLists.txt __config_site.in module.modulemap.in" do
		(v1 / n):remove()
	end
	(v1 / "__config_site"):write(config_site(b));
	(src / "libcxx/vendor/llvm/default_assertion_handler.in"):copy(v1 / "__assertion_handler")
	for _, h in { "cxxabi.h", "__cxxabi_config.h" } do
		(src / "libcxxabi/include" / h):copy(inc)
	end
	lib.copy_tree(src / "libunwind/include", inc, "*.h")
end

-- Sources are relative to `src`, where clang runs, because their names end up in the objects
local function items(b: lib.Recipe, src: Path, l: Library, posix: boolean): { lib.Item }
	local dir = src / l.dir
	local found = dir:glob(l.glob)
	if not posix and l.glob_windows then
		found = lists.concat(found, dir:glob(l.glob_windows))
	end
	local skip = lists.concat(l.skip, if posix then {} else l.skip_windows or {})
	local names: { string } = {}
	for _, f in found do
		if not table.find(skip, f:from(dir)) then
			local name: string = f:from(src)
			table.insert(names, name)
		end
	end
	return lists.map(lists.concat(names, l.extra or {}), function(name): lib.Item
		local std = if strings.ends(name, ".cpp")
			then { `-std={l.std}` }
			elseif strings.ends(name, ".c") then { "-std=c11" }
			else {}
		return { src = name, obj = b.top / "obj" / l.name / (name .. ".o"), flags = std }
	end)
end

local function elf_link_names(out: Path)
	local dir = out / "lib"
	-- Upstream installs an INPUT() script as libc++.so. We use a link, because libc++.so.1 already names c++abi
	-- and unwind, and zig's linker only searches its own -L for libraries in a script
	for _, l in w "unwind c++abi c++" do
		(dir / `lib{l}.so`):link(`lib{l}.so.1`)
	end
	-- The std of rustc and go link -lgcc_s for the unwinder. libunwind has the same _Unwind_* functions
	(dir / "libgcc_s.so"):write "INPUT(-lunwind)\n";
	(dir / "libgcc_s.a"):link "libunwind.a";
	-- Build files written for GCC add -latomic for __atomic_*. compiler-rt's builtins have those and are always
	-- linked, so the library only has to exist
	(dir / "libatomic.so"):write "/* compiler-rt builtins */\n"
end

return function(b: lib.Recipe)
	local out, p = b.out, lib.target_profile(b)
	-- libc++ includes internal headers of LLVM's libc, for example for from_chars
	local parts = w [[
		libcxx libcxxabi libunwind compiler-rt/lib/builtins libc/shared libc/src/__support libc/include libc/hdr
		runtimes cmake
	]]
	local src = lib.unpack(b, "llvm", parts)
	install_headers(b, src, out / "include")
	local dir = (out / "lib"):mkdir()
	b.cwd = src

	local options = w [[
		-O2 -nostdinc++ -fvisibility-inlines-hidden -ffunction-sections -fdata-sections -funwind-tables
		-DNDEBUG -D_LIBCPP_HAS_NO_PRAGMA_SYSTEM_HEADER -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS
		-D__STDC_LIMIT_MACROS
	]]
	local includes = { `-I{out}/include/c++/v1`, "-Ilibcxxabi/include", "-Ilibunwind/include", "-w" }
	local common = lists.concat(lib.ccflags(b), p.pic, options, includes)
	local link = lists.concat(lib.ccflags(b), { "-nostdlib++", "-shared", `-L{dir}` }, when(p.posix, "-Wl,-z,defs"))
	local coff = b.attrs.binfmt == "coff"
	-- On Windows, objects for a DLL must export symbols, and objects for the static library must not, or
	-- whatever links it would export libc++ again. So we compile both sets
	local static_only = when(
		coff,
		"-D_LIBCPP_DISABLE_VISIBILITY_ANNOTATIONS",
		"-D_LIBCXXABI_DISABLE_VISIBILITY_ANNOTATIONS",
		"-D_LIBUNWIND_HIDE_SYMBOLS"
	)

	local static: { [string]: { Path } }, shared: { [string]: { Path } } = {}, {}
	local function below(l: Library, objs: { [string]: { Path } }): { Path }
		local out: { Path } = {}
		for _, name in l.below do
			out = lists.concat(out, objs[name])
		end
		return out
	end
	for _, l in LIBRARIES do
		local sources = items(b, src, l, p.posix)
		b.log(`lib{l.name}`, `{#sources} files`)
		local flags = lists.concat(common, l.flags, if p.posix then l.posix_flags else {})
		static[l.name] = lib.compile(b, lists.concat(flags, static_only), sources)
		shared[l.name] = if coff
			then lib.compile(
				b,
				flags,
				lists.map(sources, function(it): lib.Item
					return { src = it.src, obj = b.path(`{it.obj}.dll.o`), flags = it.flags }
				end)
			)
			else static[l.name]
		lib.archive(b, dir / `lib{l.name}.a`, lists.concat(static[l.name], below(l, static)))
		if l.links and p.posix then
			local so = dir / `lib{l.name}.so.1`
			-- stylua: ignore
			b.run {
				"clang", link, `-Wl,-soname,{so.name}`, "-o", `{so}.0`, static[l.name], below(l, static), l.links,
			}
			so:link(`{so.name}.0`)
		elseif coff and l.dll then
			-- Same DLLs as llvm-mingw. The linker prefers the import library for -l<name>
			local bin = (out / "bin"):mkdir()
			local cxx = l.name == "c++"
			-- stylua: ignore
			b.run {
				"clang", link, "-o", bin / `lib{l.name}.dll`, `-Wl,--out-implib,{dir}/lib{l.name}.dll.a`,
				shared[l.name], if cxx then below(l, shared) else {}, when(cxx, "-lunwind"),
			}
		end
	end
	if p.posix then
		elf_link_names(out)
	end
end
