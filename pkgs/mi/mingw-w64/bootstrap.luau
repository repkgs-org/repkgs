--!strict
-- Builds the headers, crt and winpthreads of mingw-w64 with the same options as llvm-mingw. `headersOnly` stops
-- after the headers, which compiler-rt needs first
local lib = require "../../../bootstrap/lib"
local lists = require "../../../builder/lists"
local strings = require "../../../builder/strings"
local types = require "../../../builder/types"
local w = strings.words

local BINUTILS = {
	AR = "llvm-ar",
	RANLIB = "llvm-ranlib",
	DLLTOOL = "llvm-dlltool",
	NM = "llvm-nm",
	OBJCOPY = "llvm-objcopy",
	STRIP = "llvm-strip",
	RC = "llvm-windres",
	WINDRES = "llvm-windres",
}

local function build(b: lib.Recipe, src: types.Path, part: string, args: { string }, vars: { [string]: string })
	local cwd = (b.top / `build-{strings.replace(part, "/", "-")}`):mkdir()
	local sh = b.tool "sh"
	local env: { [string]: string } = table.clone(BINUTILS) :: any
	env.CONFIG_SHELL = sh.text
	for k, v in vars do
		env[k] = v
	end
	b.run {
		"sh ? --prefix=? --host=? --build=x86_64-build-linux-gnu --disable-dependency-tracking ?",
		src / part / "configure",
		b.out,
		b.attrs.clangTarget,
		args,
		cwd = cwd,
		env = env,
	}
	b.run { "make -j ? SHELL=?", b.njobs, sh, cwd = cwd, env = env }
	b.run { "make install SHELL=?", sh, cwd = cwd, env = env }
end

return function(b: lib.Recipe)
	local a, out = b.attrs, b.out
	local src = lib.unpack(b, "mingw-w64")
	local ucrt = "--with-default-msvcrt=ucrt"
	build(b, src, "mingw-w64-headers", { "--enable-idl", ucrt, "--with-default-win32-winnt=0x0A00" }, {})
	lib.cc_facts(out, { ["include-dirs"] = { "include" } })
	if a.headersOnly then
		return
	end

	local include, dir = `-I{out}/include`, out / "lib"
	-- stylua: ignore
	local cc = table.concat(lists.concat({ "clang" }, lib.target(b), {
		`-resource-dir={a["compiler-rt"]}`, "-isystem", `{out}/include`, "--start-no-unused-arguments",
		"-rtlib=compiler-rt", "-unwindlib=none", "-fuse-ld=lld", `-L{dir}`, "--end-no-unused-arguments",
	}), " ")
	local arm = a.cpu == "aarch64"
	local libdirs = if arm
		then w "--disable-lib32 --disable-lib64 --enable-libarm64"
		else w "--disable-lib32 --enable-lib64"
	build(
		b,
		src,
		"mingw-w64-crt",
		lists.concat(libdirs, { ucrt, "--enable-cfguard" }),
		{ CC = cc, CCAS = cc, CPPFLAGS = include }
	)
	-- clang links -lssp and -lssp_nonshared for -fstack-protector, but mingw-w64 has those functions in
	-- libmingwex. Empty archives are enough
	for _, l in { "ssp", "ssp_nonshared" } do
		b.run { "llvm-ar rcs ?", dir / `lib{l}.a` }
	end
	-- Rust's std imports from combase.dll by name (raw-dylib). mingw-w64 ships its .def file only for arm32
	-- stylua: ignore
	b.run {
		"llvm-dlltool", "-m", if arm then "arm64" else "i386:x86-64",
		"-d", src / "mingw-w64-crt/libarm32/combase.def", "-l", dir / "libcombase.a",
	}
	build(
		b,
		src,
		"mingw-w64-libraries/winpthreads",
		{ "--enable-static", "--enable-shared" },
		{ CC = cc, CPPFLAGS = include, RCFLAGS = include, LDFLAGS = `-L{dir}` }
	)
	b.log("mingw-w64", `{#dir:children()} files in lib/`)
end
