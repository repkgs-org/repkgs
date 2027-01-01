--!strict
-- Plain Makefile projects, with an optional hand-written configure script. autotools.luau builds on this
local core = require "../core"
local lists = require "../lists"
local strings = require "../strings"
local types = require "../types"

local when = lists.when

type Build = types.Build
type Options = {
	root: string,
	flags: { string },
	configureScript: string,
	configureFlags: { string },
	programs: { string },
	installFlags: { string },
	buildTarget: { string },
	testTarget: { string },
	installTarget: { string },
}

local make = {}

make.options = {
	flags = { default = {}, doc = "arguments for every make invocation (build, test, install)" },
	configureScript = {
		default = "configure",
		doc = "hand-written configure script relative to the project, run with --prefix when it exists",
	},
	configureFlags = { default = {}, doc = "extra arguments for make.configureScript" },
	programs = {
		default = {},
		doc = "programs the Makefile names without the platform's executable suffix (cc writes lua.exe, `make install` copies lua)",
	},
	installFlags = { default = {}, doc = "arguments for `make install` only" },
	buildTarget = { default = {}, doc = "make goals for build (empty: the makefile's default goal)" },
	testTarget = { default = { "check" }, doc = "make goals for test" },
	installTarget = { default = { "install" }, doc = "make goals for install" },
}

function make.setup(b: Build)
	local sh = b.which "bash" or b.tool "sh"
	b.env.CONFIG_SHELL = sh.text
	b.env.SHELL = sh.text
end

function make.configure(b: Build, o: Options)
	local script = b.cwd / o.configureScript
	if not script:exists() then
		return
	end
	-- Run it with our shell instead of the sandbox's /bin/sh
	local sh = string.match(script:read(), "^#! ?/bin/sh")
	b.run {
		if sh then { b.env.CONFIG_SHELL, `./{o.configureScript}` } else { script },
		`--prefix={b.out}`,
		o.configureFlags,
		-- Some configure scripts compile, such as cmake's bootstrap
		env = { MAKEFLAGS = `-j{b.njobs}` },
	}
end

function make.run_build(b: Build, flags: { string }, targets: { string })
	b.run { "make -j? ? ?", b.njobs, targets, flags }
end

-- VERBOSE makes automake print test-suite.log on failure
function make.run_test(b: Build, flags: { string }, targets: { string })
	b.run { "make -j? VERBOSE=1 ? ?", core.test_jobs(b), targets, flags }
end

function make.run_install(b: Build, flags: { string }, targets: { string })
	b.run { "make", targets, flags }
end

-- Some Makefiles compile the prefix in before `install` (Darwin install names), so every make run gets it.
-- Others choose flags by `UNAME := $(shell uname)` (xxhash, giflib, zstd, lz4), which must describe the target.
-- Both come first so that make.flags can override them
local function all_flags(b: Build, o: Options): { string }
	local uname = when(b.platform.cross, `UNAME={b.platform.osNames.uname}`)
	return lists.concat({ `PREFIX={b.out}`, `prefix={b.out}` }, uname, o.flags)
end

function make.build(b: Build, o: Options)
	make.run_build(b, all_flags(b, o), o.buildTarget)
end

function make.test(b: Build, o: Options)
	make.run_test(b, all_flags(b, o), o.testTarget)
end

function make.install(b: Build, o: Options)
	local exe = b.platform.ext.exe
	local programs = if exe == "" then {} else o.programs
	-- `make install` looks for the name without .exe
	for _, p in programs do
		for _, f in b.cwd:glob(`**/{p}{exe}`) do
			f:real():copy(f.parent / strings.cut_end(f.name, exe))
		end
	end
	make.run_install(b, lists.concat(all_flags(b, o), o.installFlags), o.installTarget)
	-- Restore the suffix on the installed copy
	for _, p in programs do
		local installed = b.out / "bin" / p
		if installed:exists() then
			installed:move(b.out / "bin" / `{p}{exe}`)
		end
	end
end

return make
