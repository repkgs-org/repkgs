--!strict
-- Runs autoconf's configure, then make for build, test and install
local build_cache = require "../build_cache"
local core = require "../core"
local lists = require "../lists"
local make = require "./make"
local strings = require "../strings"
local types = require "../types"

local w = strings.words

type Build = types.Build
type Path = types.Path
type Options = {
	root: string,
	flags: { string },
	makeFlags: { string },
	configureScript: string,
	outOfTree: boolean,
	installFlags: { string },
	buildTarget: { string },
	testTarget: { string },
	installTarget: { string },
}

local autotools = {}

autotools.options = {
	flags = { default = {}, doc = "extra arguments for configure" },
	makeFlags = { default = {}, doc = "arguments for every make invocation (build, test, install)" },
	configureScript = { default = "configure", doc = "configure script relative to the project" },
	outOfTree = { default = true, doc = "configure from a separate build directory" },
	installFlags = { default = {}, doc = "arguments for `make install` only" },
	buildTarget = { default = {}, doc = "make goals for build (empty: the makefile's default goal)" },
	testTarget = { default = { "check" }, doc = "make goals for test" },
	installTarget = { default = { "install" }, doc = "make goals for install" },
}

autotools.setup = make.setup

function autotools.workdir(b: Build, o: Options): Path
	return if o.outOfTree then b.build else core.project_dir(b, o.root)
end

-- Upstream fixes for generated files that old tarballs still ship
local BACKPORTS = {
	-- Without NLS, gnulib's `((void) d, gettext (s))` hides the literal from -Wformat-security
	{
		file = "gettext.h",
		old = "((void) (Domainname), gettext (Msgid))",
		new = "gettext (Msgid)",
	},
	{
		file = "gettext.h",
		old = "((void) (Category), dgettext (Domainname, Msgid))",
		new = "dgettext (Domainname, Msgid)",
	},
	-- Relinking a C++ library with -nostdlib, libtool < 2.5 loses compiler-rt's builtins (___chkstk_ms,
	-- __divti3). configure keeps only the -l and -L words of `$CC -v`, and ltmain drops static archives
	{
		file = "configure",
		old = "    -L* | -R* | -l*)\n       # Some compilers place",
		new = "    -L* | -R* | -l* | */libclang_rt.*.a)\n       # Some compilers place",
	},
	-- config.sub from 2018-05 to 2020-12 validates cpu names but does not know loongarch
	{
		file = "config.sub",
		old = "| riscv | riscv32 | riscv64 \\",
		new = "| loongarch32 | loongarch64 | riscv | riscv32 | riscv64 \\",
	},
	{
		file = "ltmain.sh",
		old = "\t    # Linking convenience modules into shared libraries is allowed,\n",
		new = '\t    case $deplib in */libgcc*.$libext | */libclang_rt*.$libext) deplibs="$deplib $deplibs"; continue ;; esac\n'
			.. "\t    # Linking convenience modules into shared libraries is allowed,\n",
	},
}

-- Keeps mtimes, because make regenerates the shipped docs when configure is newer (flex.info needs makeinfo)
local function backports(b: Build)
	for _, p in BACKPORTS do
		for _, f in b.src:naming(p.old, p.file) do
			local mtime = f.mtime
			f:replace(p.old, p.new)
			f:touch(mtime)
		end
	end
end

-- The program configure uses as INSTALL. Some packages record its path in installed files (ruby's rbconfig.rb,
-- python's sysconfig), where the seed's store path would become a runtime reference. A bare `install` does not
-- work either, because configure prepends ../ in each subdirectory. So we use a copy in the build directory and
-- replace its path in the output afterwards. The seed's binary is static and runs from anywhere
local function install_tool(b: Build): Path
	return b.build / "install"
end

local function unrecord_install_tool(b: Build)
	b.out:make_writable() -- some files are installed with mode 0111
	for _, f in b.out:naming(install_tool(b)) do
		local text = f:read()
		-- Replacing text in a binary would shift its contents
		if not strings.has(text, "\0") and utf8.len(text) then
			f:write(strings.replace(text, install_tool(b), "install"))
		end
	end
end

-- gnulib's own tests replace nanosleep and pthread functions, which collides with the inline ones in
-- winpthreads
local function stub_gnulib_tests(b: Build)
	for _, makefile in b.cwd:glob "{gnulib-tests,tests}/Makefile" do
		if strings.has(makefile:read(), "test-nanosleep") then
			makefile:write "all install check clean distclean:\n\t@:\n.PHONY: all install check clean distclean\n"
			b.log("gnulib-tests", `{makefile.parent:from(b.cwd)}: skipped on {b.platform.os}`)
		end
	end
end

-- Prefix, cache file and INSTALL are passed through the environment (nix/config.site), because configure
-- records its arguments and they must not contain build paths
function autotools.configure(b: Build, o: Options)
	-- Plain text, because Path would normalize `source/./configure`. That spelling becomes srcdir, which ends
	-- up in __FILE__ and DWARF
	local script = `{b.src}/{o.root}/{o.configureScript}`
	-- Always pass both. When --host and --build are equal, configure runs its test programs. When they differ,
	-- it treats the build as cross and does not
	local arguments = lists.concat(
		w "--disable-nls --disable-dependency-tracking --disable-static --enable-shared",
		{ `--host={b.platform.gnuTriple}`, `--build={b.platform.buildTriple}` },
		o.flags
	)
	local cache = b.build / "config.cache"
	-- Before the key, which has to hash the script that runs
	backports(b)
	-- config.site is part of the key because the cache still has answers that were removed there
	local key = build_cache.key(b, "autoconf", { b.path(script), b.path(b.env.CONFIG_SITE) }, arguments)
	b.log("config.cache", if build_cache.restore(b, key, cache) then "restored" else "cold");
	-- The seed's `install` is a link to toybox, which picks the tool by the name it was called as
	(b.seed / "install"):real():copy(install_tool(b))
	b.run {
		b.env.CONFIG_SHELL,
		script,
		arguments,
		env = { PKGS_PREFIX = b.out, PKGS_CONFIG_CACHE = cache, INSTALL = `{install_tool(b)} -c` },
	}
	build_cache.store(b, key, cache)
	if not b.platform.posix then
		stub_gnulib_tests(b)
	end
end

function autotools.build(b: Build, o: Options)
	make.run_build(b, o.makeFlags, o.buildTarget)
end

function autotools.test(b: Build, o: Options)
	make.run_test(b, o.makeFlags, o.testTarget)
end

function autotools.install(b: Build, o: Options)
	make.run_install(b, lists.concat(o.makeFlags, o.installFlags), o.installTarget)
	unrecord_install_tool(b)
end

return autotools
