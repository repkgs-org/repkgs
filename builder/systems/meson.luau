--!strict
local core = require "../core"
local lists = require "../lists"
local strings = require "../strings"
local types = require "../types"

type Build = types.Build
type Path = types.Path
type Options = {
	root: string,
	defs: { [string]: boolean | string | number },
	flags: { string },
	skipTests: { string },
}

local meson = {}

meson.options = {
	defs = {
		default = {},
		type = "record",
		doc = "-D options, merged over prefix/libdir/buildtype defaults",
	},
	flags = { default = {}, doc = "extra arguments for meson setup" },
	skipTests = { default = {}, doc = "regexes on `meson test --list` names" },
}

function meson.workdir(b: Build): Path
	return b.build
end

-- meson reads machine definitions from files, not from the environment. The native file gets a pkg-config that
-- finds nothing, so that build tools never link target libraries. With sizes and alignments as properties,
-- cc.sizeof() works without running a program. cc.run() and tests still use the emulator
local function cross_files(b: Build): { string }
	local p, env = b.platform, b.env
	local macos = p.os == "macos"
	local emulator = table.concat(p.emulator, "', '")
	local host = {
		"[binaries]",
		"c = 'cc'",
		"cpp = 'c++'",
		"ar = 'llvm-ar'",
		"nm = 'llvm-nm'",
		"strip = 'llvm-strip'",
		"objcopy = 'llvm-objcopy'",
		"pkg-config = 'pkg-config'",
		"cmake = 'cmake'",
		if macos then "objc = 'cc'\nobjcpp = 'c++'" else "",
		if emulator ~= "" then `exe_wrapper = ['{emulator}']` else "",
		"[properties]",
		"needs_exe_wrapper = true",
		"sizeof_void_p = 8",
		`sizeof_long = {if p.os == "windows" then 4 else 8}`,
		"sizeof_size_t = 8",
		"alignment_void_p = 8",
		"alignment_double = 8",
		`sys_root = '{env.PKGS_SYSROOT or ""}'`,
		`pkg_config_libdir = '{env.PKG_CONFIG_PATH or ""}'`,
		"[host_machine]",
		`system = '{p.osNames.meson}'`,
		`kernel = '{p.osNames.mesonKernel}'`,
		`cpu_family = '{p.names.meson}'`,
		`cpu = '{p.cpu}'`,
		"endian = 'little'",
		if macos then "subsystem = 'macos'" else "",
	}
	local native = {
		"[binaries]",
		`c = '{env.CC_FOR_BUILD}'`,
		`cpp = '{env.CXX_FOR_BUILD}'`,
		"ar = 'llvm-ar'",
		"strip = 'llvm-strip'",
		`pkg-config = '{env.PKG_CONFIG_FOR_BUILD}'`,
	}
	local cross_file, native_file = b.build / "cross.ini", b.build / "native.ini"
	cross_file:write(table.concat(host, "\n"))
	native_file:write(table.concat(native, "\n"))
	return { "--cross-file", cross_file.text, "--native-file", native_file.text }
end

function meson.configure(b: Build, o: Options)
	local defs: { { any } } = {
		{ "prefix", b.out },
		{ "libdir", "lib" },
		{ "sbindir", "bin" },
		{ "buildtype", "plain" }, -- cc already adds -O2 -g
		{ "default_library", "shared" },
		{ "wrap_mode", "nodownload" },
		{ "auto_features", "disabled" }, -- packages must enable optional features explicitly
	}
	-- The package's definitions override ours
	local all = b.json.object(lists.concat(defs, b.json.pairs(o.defs)))
	local args: { string } = {}
	for name, value in all do
		table.insert(args, `-D{name}={value}`)
	end
	b.run {
		{ "meson", "setup", ".", core.project_dir(b, o.root) },
		if b.platform.cross then cross_files(b) else {},
		args,
		o.flags,
	}
end

function meson.build(b: Build)
	b.run { "ninja -j?", b.njobs }
end

-- meson cannot exclude tests, so we list all and pass the names that match no skipTests regex
function meson.test(b: Build, o: Options)
	local names: { string } = {}
	if #o.skipTests > 0 then
		local patterns: { string } = {}
		for _, s in o.skipTests do
			patterns = lists.concat(patterns, { "-e", s })
		end
		local all = b.output "meson test --list"
		local kept = b.try { "grep", "-vE", patterns, input = all }
		assert(kept.code <= 1, `meson.skipTests: {kept.err}`)
		if kept.out == "" then
			b.log("meson-test", "every test matches meson.skipTests")
			return
		end
		names = strings.lines(kept.out)
	end
	b.run { "meson test --no-rebuild --print-errorlogs --num-processes ? ?", core.test_jobs(b), names }
end

function meson.install(b: Build)
	b.run "meson install --no-rebuild"
end

return meson
