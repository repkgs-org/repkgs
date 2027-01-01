--!strict
-- Builds the clang, lld and object tools that compile the whole set, for all targets, linked with the libraries
-- of stage1. libLLVM is shared so that plugins can link against it
local lib = require "../../../bootstrap/lib"
local lists = require "../../../builder/lists"
local strings = require "../../../builder/strings"
local types = require "../../../builder/types"
local w = strings.words

type Path = types.Path

-- zlib and zstd for compressed debug sections (rustc asks lld for zlib). Static, in one prefix for cmake to
-- find
local function complibs(b: lib.Recipe): Path
	local prefix = b.top / "complibs"
	local include, dir = (prefix / "include"):mkdir(), (prefix / "lib"):mkdir()
	local function library(name: string, flags: { string }, sources: { Path })
		local items = lib.objects(sources, prefix / "obj" / name)
		lib.archive(b, dir / name, lib.compile(b, lists.concat({ "-O2", "-fPIC" }, flags), items, "cc"))
	end
	local zstd, zlib = b.path(b.attrs.zstd) / "lib", b.path(b.attrs.zlib)
	library(
		"libzstd.a",
		w "-DZSTD_DISABLE_ASM -DZSTD_LEGACY_SUPPORT=0 -DZSTD_MULTITHREAD",
		zstd:glob "{common,compress,decompress}/*.c"
	)
	library("libz.a", { "-DHAVE_UNISTD_H", "-D_LARGEFILE64_SOURCE=1" }, zlib:glob "*.c")
	for _, h in { zstd / "zstd.h", zstd / "zdict.h", zstd / "zstd_errors.h", zlib / "zlib.h", zlib / "zconf.h" } do
		h:copy(include)
	end
	return prefix
end

local TOOLS = w [[
	llvm-ar llvm-ranlib llvm-nm llvm-objcopy llvm-strip llvm-objdump llvm-readelf llvm-readobj llvm-size
	llvm-strings llvm-symbolizer llvm-cxxfilt llvm-cov llvm-profdata llvm-rc llvm-mt llvm-ml llvm-lib
	llvm-dlltool llvm-windres llvm-install-name-tool llvm-lipo llvm-otool dsymutil
]]

local OPTIONS = w [[
	-DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=cc -DCMAKE_CXX_COMPILER=c++
	-DCMAKE_INSTALL_RPATH=$ORIGIN/../lib -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DLLVM_ENABLE_PROJECTS=clang;lld
	-DLLVM_LINK_LLVM_DYLIB=ON -DLLVM_BUILD_LLVM_DYLIB=ON -DCLANG_LINK_CLANG_DYLIB=ON -DLLVM_ENABLE_ZLIB=FORCE_ON
	-DZLIB_USE_STATIC_LIBS=ON -DLLVM_ENABLE_ZSTD=FORCE_ON -DLLVM_USE_STATIC_ZSTD=ON -DLLVM_ENABLE_LIBXML2=OFF
	-DLLVM_ENABLE_TERMINFO=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_LIBPFM=OFF -DLLVM_INCLUDE_TESTS=OFF
	-DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_DOCS=OFF -DCLANG_INCLUDE_TESTS=OFF
	-DCLANG_INCLUDE_DOCS=OFF -DCLANG_ENABLE_ARCMT=OFF -DCLANG_ENABLE_STATIC_ANALYZER=OFF
	-DCLANG_TOOL_CLANG_REPL_BUILD=OFF -DCLANG_ENABLE_HLSL=OFF -DCLANG_DEFAULT_LINKER=lld
	-DCLANG_DEFAULT_RTLIB=compiler-rt -DCLANG_DEFAULT_UNWINDLIB=libunwind -DCLANG_DEFAULT_CXX_STDLIB=libc++
	-DCLANG_DEFAULT_OBJCOPY=llvm-objcopy -DLLVM_INSTALL_TOOLCHAIN_ONLY=ON
]]

return function(b: lib.Recipe)
	local a, out = b.attrs, b.out
	local parts = w "llvm clang lld libc cmake third-party libunwind/include runtimes/cmake"
	b.cwd = lib.unpack(b, "llvm-project", parts)
	for _, p in a.patches do
		b.run { "patch -p1 -i ?", p }
	end
	local shell = `SHELL={b.tool "sh"}`
	local build = b.top / "build"
	-- stylua: ignore
	b.run {
		"cmake", "-S", "llvm", "-B", build, "-G", "Unix Makefiles", OPTIONS,
		`-DCMAKE_MAKE_PROGRAM={b.tool("make")}`, `-DCMAKE_INSTALL_PREFIX={out}`,
		`-DCMAKE_AR={b.tool("llvm-ar")}`, `-DCMAKE_RANLIB={b.tool("llvm-ranlib")}`,
		`-DCMAKE_PREFIX_PATH={complibs(b)}`, `-DPython3_EXECUTABLE={b.tool("python3")}`,
		`-DLLVM_TARGETS_TO_BUILD={a.targets}`, `-DLLVM_HOST_TRIPLE={a.clangTarget}`,
		`-DLLVM_DEFAULT_TARGET_TRIPLE={a.clangTarget}`, `-DLLVM_PARALLEL_LINK_JOBS={math.min(4, b.njobs)}`,
		`-DLLVM_TOOLCHAIN_TOOLS={table.concat(TOOLS, ";")}`,
	}
	b.run { "make -C ? -j ? ?", build, b.njobs, shell }
	b.run { "make -C ? install ?", build, shell }

	local bin, dir = out / "bin", out / "lib"
	-- Remove what we do not use: wrappers for offloading and sycl, refactoring tools, python scripts, and the C
	-- API libraries
	for _, f in bin:glob "{clang-*,diagtool,git-clang-format,hmaptool,*-arch}" do
		if not f.name:match "^clang%-%d" then
			f:remove()
		end
	end
	for _, f in dir:glob "lib{clang,LTO,Remarks}.so*" do
		f:remove()
	end
	for _, d in w "share include/llvm-c include/clang-c" do
		(out / d):remove()
	end
	local binaries = lists.filter(out:glob "{bin/*,lib/*.so*}", function(f: Path)
		return f.kind == "file"
	end)
	b.run { "llvm-strip --strip-all ?", binaries }
	for _, n in w "ar ranlib nm objcopy objdump strip readelf size strings c++filt addr2line" do
		(bin / n):link(`llvm-{n}`)
	end
	-- The binaries look for these libraries in $ORIGIN/../lib
	for _, l in b.path(a.sysroot):glob "lib/lib{c++,c++abi,unwind}.so.[0-9]" do
		l:real():copy(dir)
	end
	b.log("toolchain", strings.lines(b.output { bin / "clang", "--version" })[1])
end
