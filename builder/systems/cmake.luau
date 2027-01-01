--!strict
local build_cache = require "../build_cache"
local core = require "../core"
local lists = require "../lists"
local strings = require "../strings"
local types = require "../types"

local insert = table.insert

local when = lists.when

type Build = types.Build
type Path = types.Path
type Options = {
	root: string,
	defs: { [string]: boolean | string | number },
	flags: { string },
	skipTests: { string },
}

local SYSROOT_LIBS = "systems/sysroot-libs.cmake"

local cmake = {}

cmake.options = {
	defs = {
		default = {},
		type = "record",
		doc = "-D cache entries. true/false render ON/OFF, packages their store path",
	},
	flags = { default = {}, doc = "extra arguments for cmake at configure time" },
	skipTests = { default = {}, doc = "ctest -E regexes" },
}

function cmake.workdir(b: Build): Path
	return b.build
end

local function definitions(b: Build, o: Options): { string }
	local p = b.platform
	local prefixes = lists.map(b.deps, function(d)
		return d.root.text
	end)
	local defs: { { any } } = {
		{ "CMAKE_INSTALL_PREFIX", b.out },
		{ "CMAKE_BUILD_TYPE", "Release" },
		{ "CMAKE_INSTALL_LIBDIR", "lib" },
		{ "CMAKE_INSTALL_SBINDIR", "bin" },
		-- Some projects include GNUInstallDirs only under if(UNIX) but use its variables everywhere. When
		-- empty, "${CMAKE_INSTALL_INCLUDEDIR}/foo" installs to /foo, and DLLs land in the prefix root where
		-- nothing finds them
		{ "CMAKE_INSTALL_INCLUDEDIR", "include" },
		{ "CMAKE_INSTALL_BINDIR", "bin" },
		{ "CMAKE_PREFIX_PATH", table.concat(prefixes, ";") },
		{ "CMAKE_SYSTEM_PREFIX_PATH", p.sysroot },
		-- Turns find_library results inside the sysroot into -l and -framework flags
		{ "CMAKE_PROJECT_TOP_LEVEL_INCLUDES", b.builder / SYSROOT_LIBS },
		{ "PKGS_SYSROOT", p.sysroot },
		{ "BUILD_SHARED_LIBS", true },
		{ "BUILD_TESTING", b.tests_run },
	}
	local function add(name: string, value: any)
		insert(defs, { name, value } :: { any })
	end
	if p.cross then
		add("CMAKE_SYSTEM_NAME", p.osNames.cmake)
		add("CMAKE_SYSTEM_PROCESSOR", p.cpu)
		if p.os == "windows" then
			-- cmake leaves this empty when CMAKE_SYSTEM_NAME is set by hand, and zeromq derives _WIN32_WINNT
			-- from it
			add("CMAKE_SYSTEM_VERSION", "10.0")
		end
	end
	if p.os == "macos" then
		-- cmake's Darwin.cmake looks for usr/ and the frameworks here
		add("CMAKE_OSX_SYSROOT", p.sysroot)
	end
	if #p.emulator > 0 then
		add("CMAKE_CROSSCOMPILING_EMULATOR", table.concat(p.emulator, ";"))
	end
	-- The package's definitions override ours
	local all = b.json.object(lists.concat(defs, b.json.pairs(o.defs)))
	local args: { string } = {}
	for name, value in all do
		insert(args, `-D{name}={if value == true then "ON" elseif value == false then "OFF" else value}`)
	end
	return args
end

type Entry = { name: string, value: string }

-- The INTERNAL entries of a CMakeCache.txt. Follows cmState::ParseCacheEntry: keys with a
-- colon are quoted, trailing blanks are dropped, and values that end in a blank are in single quotes
function cmake.internal_entries(lines: { string }): { Entry }
	local entries: { Entry } = {}
	for _, line in lines do
		local key, kind, value = line:match '^"([^"]*)":([^=]*)=(.*)$'
		if not key then
			key, kind, value = line:match "^([^=:]*):([^=]*)=(.*)$"
		end
		if key and value and kind == "INTERNAL" then
			local trimmed = value:match "^(.*[^\r\t ])" or value
			insert(entries, { name = key, value = trimmed:match "^'(.*)'$" or trimmed })
		end
	end
	return entries
end

-- Turns the CMakeCache.txt of a first configure into a script for `cmake -C`
local function probe_results(b: Build): string
	local script: { string } = {}
	for _, entry in cmake.internal_entries((b.cwd / "CMakeCache.txt"):lines()) do
		local suffix = entry.name:match "%-(%u+)$"
		local property = suffix == "ADVANCED" or suffix == "STRINGS" or suffix == "MODIFIED"
		-- cmake's own entries follow from our -D flags
		if not property and not strings.starts(entry.name, "CMAKE_") then
			insert(script, `set([[{entry.name}]] [==[{entry.value}]==] CACHE INTERNAL "")`)
		end
	end
	return table.concat(script, "\n")
end

function cmake.configure(b: Build, o: Options)
	local source = core.project_dir(b, o.root)
	local args = lists.concat(definitions(b, o), o.flags)
	-- Results of check_*, try_compile and pkg_check_modules are INTERNAL cache entries, and we reuse them for
	-- the next build with the same key. The key covers the cmake files, arguments, dependencies and prefix, so
	-- entries that contain paths stay valid. sysroot-libs.cmake is hashed by content, because its path changes
	-- with any edit in builder/
	local files = lists.concat(source:files { "CMakeLists.txt", "*.cmake" }, { b.builder / SYSROOT_LIBS })
	local key_args = lists.map(args, function(arg)
		return strings.replace(arg, b.builder, "builder")
	end)
	local key = build_cache.key(b, "cmake", files, key_args)
	local init = b.build / "probe-init.cmake"
	local had = build_cache.restore(b, key, init)
	b.log("cmake-probes", if had then "restored" else "cold")
	b.run {
		{ "cmake", "-S", source, "-B", ".", "-G", "Ninja" },
		when(had, "-C", init),
		args,
	}
	if not had then
		init:write(probe_results(b))
		build_cache.store(b, key, init)
	end
end

function cmake.build(b: Build)
	b.run { "cmake --build . -j?", b.njobs }
end

function cmake.test(b: Build, o: Options)
	local exclude = when(#o.skipTests > 0, "-E", table.concat(o.skipTests, "|"))
	b.run { "ctest --output-on-failure -j ? ?", core.test_jobs(b), exclude }
end

function cmake.install(b: Build)
	b.run "cmake --install ."
end

return cmake
