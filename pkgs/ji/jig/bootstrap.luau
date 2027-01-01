--!strict
-- Builds jig once for the build machine as a static binary against musl. Installed as bin/clang and bin/clang++
-- without a config, it is the compile cache for the rest of the bootstrap. cc.luau copies the same binary next
-- to a config for each platform
local lib = require "../../../bootstrap/lib"
local lists = require "../../../builder/lists"
local strings = require "../../../builder/strings"
local types = require "../../../builder/types"
local w = strings.words

type Path = types.Path

-- The portable C code plus the hand-written versions for the cpu: .S files on x86-64, intrinsics for NEON
local function blake3(b: lib.Recipe, src: Path): { Path }
	local simd: { Path }, defs = {}, {}
	if b.attrs.cpu == "x86_64" then
		simd = src:glob "blake3_{sse2,sse41,avx2,avx512}_x86-64_unix.S"
	elseif b.attrs.cpu == "aarch64" then
		simd, defs = { src / "blake3_neon.c" }, { "-DBLAKE3_USE_NEON=1" }
	else
		defs = w [[
			-DBLAKE3_NO_SSE2 -DBLAKE3_NO_SSE41 -DBLAKE3_NO_AVX2 -DBLAKE3_NO_AVX512 -DBLAKE3_USE_NEON=0
		]]
	end
	local sources = lists.concat({ src / "blake3.c", src / "blake3_dispatch.c", src / "blake3_portable.c" }, simd)
	local flags = lists.concat(lib.ccflags(b), { "-O3", "-fPIC", `-I{src}` }, defs)
	return lib.compile(b, flags, lib.objects(sources, b.top / "obj/blake3"))
end

-- Single-threaded and without legacy formats. No asm, because huf_decompress_amd64.S needs CET notes that we do
-- not generate
local function zstd(b: lib.Recipe, src: Path): { Path }
	local options = w "-O2 -fPIC -DZSTD_DISABLE_ASM -DZSTD_LEGACY_SUPPORT=0 -DXXH_NAMESPACE=ZSTD_"
	local flags = lists.concat(lib.ccflags(b), options)
	return lib.compile(b, flags, lib.objects(src:glob "{common,compress,decompress}/*.c", b.top / "obj/zstd"))
end

-- No exceptions, because hardened libc++ traps on every failed check. Our own code also traps on overflow,
-- truncation, bad shifts and out of bounds indexes. BLAKE3 is built without these flags, since a hash wraps on
-- purpose
local CXXFLAGS = w [[
	-x c++ -std=c++26 -stdlib=libc++ -O2 -Wall -Wextra -Werror -Wno-unused-command-line-argument
	-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_EXTENSIVE -fno-exceptions
	-fsanitize=signed-integer-overflow,unsigned-integer-overflow,shift,integer-divide-by-zero
	-fsanitize=implicit-integer-truncation,implicit-integer-sign-change,bounds,pointer-overflow
	-fsanitize-trap=all -fno-sanitize-recover=all
]]

return function(b: lib.Recipe)
	local a = b.attrs
	local b3, zs, src = b.path(a.blake3) / "c", b.path(a.zstd) / "lib", b.path(a.jig)
	local json = (b.top / "json"):mkdir()
	b.path(a.json_hpp):copy(json / "json.hpp")
	local libraries = lists.concat(blake3(b, b3), zstd(b, zs))

	local driver = lists.without(lib.ccflags(b), { "-unwindlib=none" })
	-- stylua: ignore
	local flags = lists.concat(driver, CXXFLAGS, {
		`-DJIG_STORE_DIR="{a.storeDir}"`, "-isystem", b3.text, "-isystem", json.text, "-isystem", zs.text, `-I{src}`,
	})
	local obj = b.top / "obj/jig"
	local objs = lib.compile(b, flags, lib.objects(src:glob "*.cc", obj))
	local main, test = obj / "main.cc.o", obj / "jig_test.cc.o"
	local common = lists.concat(lists.without(objs, { main, test }), libraries)
	local link = lists.concat({ `{a.llvm}/bin/clang++` }, driver, w "-unwindlib=libunwind -stdlib=libc++ -static-pie")
	b.run { "? -o jig_test ? ?", link, test, common }
	b.run { "./jig_test" }

	local bin = (b.out / "bin"):mkdir()
	local jig = bin / "jig"
	b.run { link, "-o", jig, main, common }
	b.run { "llvm-strip", jig }
	-- /proc/self/exe resolves to jig, which finds no config here and so uses JIG_CC. jig treats names with "++"
	-- as C++
	for _, n in { "clang", "clang++" } do
		(bin / n):link "jig"
	end
end
