--!strict
-- The environment of every program in the build. `load` applies the parts in order, so the build tools' and the
-- package's own `env` win
local exports = require "./exports"
local hardening = require "./hardening"
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

type Build = types.Build
type Path = types.Path
type Env = { [string]: string }

local env = {}

local function texts(list: { any }): { string }
	return lists.map(list, tostring)
end

local function dep_roots(b: Build): { Path }
	return lists.map(b.deps, function(d: types.Dep)
		return d.root
	end)
end

-- npm, pnpm, bun, luarocks and gem need a writable HOME. CI and TERM=dumb prevent prompts and status lines: the
-- builder's stdout is a pty, where ninja would overwrite its line instead of logging each step
local function sandbox_dirs(b: Build): Env
	local home = (b.top / "home"):mkdir()
	local path = lists.map(b.build_dependencies, function(d: Path)
		return `{d}/bin`
	end)
	return {
		PATH = b.join_paths(path),
		HOME = home.text,
		XDG_CACHE_HOME = `{home}/.cache`,
		XDG_DATA_HOME = `{home}/.local/share`,
		XDG_CONFIG_HOME = `{home}/.config`,
		TMPDIR = b.top.text,
		CI = "true",
		TERM = "dumb",
		out = b.out.text,
	}
end

-- Removes sources of nondeterminism. 1980-01-01 is the earliest mtime that ZIP archives (wheels, jars) can
-- store. clang derives __DATE__ from SOURCE_DATE_EPOCH
local function reproducible(config_site: string): Env
	return {
		SOURCE_DATE_EPOCH = "315532800",
		TZ = "UTC",
		LC_ALL = "C.UTF-8",
		ZERO_AR_DATE = "1",
		PERL_HASH_SEED = "0",
		PYTHONHASHSEED = "0",
		KBUILD_BUILD_TIMESTAMP = "@315532800",
		KBUILD_BUILD_USER = "pkgs",
		KBUILD_BUILD_HOST = "pkgs",
		CONFIG_SITE = config_site,
	}
end

-- Every store path this build reads from, including the sysroot and seed headers listed in the toolchain's
-- etc/roots. jig maps masked paths in its manifests back to files through this list only
local function store_roots(b: Build): { string }
	local roots: { string } = lists.concat(texts(dep_roots(b)), texts(b.build_dependencies))
	local cc = b.which "cc"
	if cc then
		roots = lists.concat(roots, strings.words((cc.parent.parent / "etc/roots"):read()))
	end
	return lists.unique(roots)
end

-- Search paths for dependencies and the settings for jig's cache. Keys use content identity, so a rebuilt but
-- identical dependency still hits. The prefix map keeps build and store paths out of DWARF and __FILE__
local function toolchain(b: Build): Env
	local prefixes = { `{b.top}=/build` }
	local function mask(roots: { Path }, under: string)
		for _, p in roots do
			table.insert(prefixes, `{p}=/{under}/{p.name:sub(34)}`) -- without the store hash
		end
	end
	mask(dep_roots(b), "deps")
	mask(b.build_dependencies, "tools")
	return {
		CC = "cc",
		CXX = "c++",
		AR = "llvm-ar",
		RANLIB = "llvm-ranlib",
		NM = "llvm-nm",
		STRIP = "llvm-strip",
		PKG_CONFIG_PATH = b.join_paths(exports.dirs(b.deps, "pkgconfigDirs")),
		CMAKE_PREFIX_PATH = table.concat(texts(dep_roots(b)), ";"),
		ACLOCAL_PATH = b.join_paths(exports.dirs(b.deps, "aclocalDirs")),
		JIG_LOG = `{b.top}/jig.log`,
		JIG_LOG_ARGS = `{b.top}/jig-uncached.log`,
		JIG_STORE_IDENTITY = "content",
		JIG_STORE_ROOTS = table.concat(store_roots(b), " "),
		PKGS_PREFIX_MAP = table.concat(prefixes, ":"),
	}
end

-- $PKGS_CC holds the flags that jig adds to every cc call for the target. They are keyed by toolchain root, so
-- cc-build gets none of them. CFLAGS would not work, because a Makefile that sets CFLAGS would drop them
local function package_cc(b: Build): Env
	local cc: types.Cc = b.spec.cc or {}
	local h = hardening.enabled_flags(b.platform, cc)
	local function dir_flags(flag: string, field: "includeDirs" | "libDirs"): { string }
		return lists.map(exports.dirs(b.deps, field), function(d: Path)
			return flag .. d.text
		end)
	end
	-- Dependency directories are searched after the project's own, as /usr would be: -isystem for headers, and
	-- jig appends -L last
	local defaults = {
		"-O2",
		if b.spec.debug then "-g" else "-g0",
		"-fno-omit-frame-pointer",
		"-mno-omit-leaf-frame-pointer",
	}
	local flags = {
		cflags = lists.concat(dir_flags("-isystem", "includeDirs"), defaults, h.cflags, cc.cflags or {}),
		cxxflags = lists.concat(h.cxxflags, cc.cxxflags or {}),
		ldflags = lists.concat(dir_flags("-L", "libDirs"), h.ldflags, cc.ldflags or {}),
	}
	local root = b.tool("cc"):real().parent.parent
	local record = b.json.record(flags, { "cflags", "cxxflags", "ldflags" })
	return {
		PKGS_CC = b.json.encode(b.json.object { { root.text, record } :: { any } }),
		CARGO_PROFILE_RELEASE_DEBUG = if b.spec.debug then "full" else "none",
		CARGO_PROFILE_RELEASE_STRIP = "none",
	}
end

-- rustc and go only use jig when the environment says so. Set it for every build, because other build systems
-- call them too: maturin from pyapp, cargo from napi-rs npm packages, `go build` from Makefiles. Incremental
-- artefacts are not cacheable
function env.compiler_caches(b: Build): Env
	local out: Env = {}
	local rustc = b.which "rustc"
	if rustc then
		out.RUSTC = rustc.text
		out.RUSTC_WRAPPER = b.tool("rustcwrap").text
		out.CARGO_INCREMENTAL = "0"
	end
	if b.which "go" then
		out.GOCACHEPROG = b.tool("gocacheprog").text
	end
	return out
end

function env.put(b: Build, part: Env)
	for k, v in part do
		b.env[k] = tostring(v)
	end
end

function env.load(b: Build, config_site: string)
	env.put(b, sandbox_dirs(b)) -- sets PATH, which the next parts use to find tools
	env.put(b, reproducible(config_site))
	env.put(b, toolchain(b))
	env.put(b, package_cc(b))
	-- Exported variables are for programs that run during the build, so they come from build tools and not from
	-- target dependencies
	for _, d in b.build_dependencies do
		env.put(b, exports.of(b, d).env)
	end
	env.put(b, b.spec.env or {})
end

return env
