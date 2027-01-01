--!strict
-- Changes that affect cached dependencies must change the cache key. Fake programs replace the tools, and the fake
-- jig records the keys
local strings = require "@builder/strings"
local autotools = require "@builder/systems/autotools"
local cabal = require "@builder/systems/cabal"
local check = require "@builder/check"
local mix = require "@builder/systems/mix"
local rebar3 = require "@builder/systems/rebar3"
local types = require "@builder/types"

local w = strings.words

return function(b: types.Build, t: check.Check)
	b.cache, b.njobs, b.spec.debug = true, 1, false
	b.src, b.build, b.out = (b.top / "src"):mkdir(), (b.top / "build"):mkdir(), b.top / "prefix"
	b.cwd = b.src
	b.build_dependencies = { (b.top / "0123456789abcdfghijklmnpqrsvwxyz-hex"):mkdir() }
	b.env.PKGS_CC = '{"/cc":["-O2"]}'
	b.env.PATH = `{b.top}/bin:{b.env.PATH}`
	local calls, deps = b.top / "calls", (b.top / "deps"):mkdir().text
	local function program(name: string, script: string)
		local file = b.top / "bin" / name
		file:write(`#!/bin/sh\n{script}\n`)
		file:make_executable()
	end
	program("jig", `case $2 in get*) echo "$3" >{calls}; exit 1 ;; esac`)
	program("ghc", [[echo ' ("Project Unit Id","ghc-9")']])
	for _, name in w "cc ghc-pkg jsem mix rebar3" do
		program(name, "")
	end
	(b.src / "mix.lock"):write "%{}\n"
	program("install", "")
	b.seed = b.top / "bin"
	b.platform = { gnuTriple = "x", buildTriple = "x", posix = true } :: any
	b.env.CONFIG_SHELL, b.env.CONFIG_SITE = "mix", (b.top / "config.site").text
	for _, file in { b.src / "configure", b.top / "config.site" } do
		file:write ""
	end

	local keys = {
		autotools = function(): string
			autotools.configure(b, { root = ".", configureScript = "configure", flags = {} } :: any)
			return calls:read()
		end,
		cabal = function(): string
			cabal.setup(b, { root = ".", deps = deps, flags = {}, exes = {}, project = "" })
			return b.env.CABAL_UNIT_KEY
		end,
		mix = function(): string
			mix.setup(b, { root = ".", deps = deps, escript = {}, flags = {} })
			return calls:read()
		end,
		rebar3 = function(): string
			rebar3.setup(b, { root = ".", deps = deps, flags = {} })
			return calls:read()
		end,
	}
	local function changes(name: string, what: string, change: () -> ())
		local before = keys[name]()
		t.eq(`{name}: the same build has the same key`, keys[name](), before)
		change()
		t.ok(`{name}: {what} changes the key`, keys[name]() ~= before)
	end

	for name in keys do
		changes(name, "a cc flag", function()
			b.env.PKGS_CC = `\{"/cc":["{name}"]}`
		end)
		changes(name, "a library", function()
			b.roots = { b.path(`/nix/store/{name}`) }
		end)
	end
	changes("autotools", "config.site", function()
		b.path(b.env.CONFIG_SITE):write "changed"
	end)
	for _, f in
		{
			{ "autotools", "configure" },
			{ "mix", "config/config.exs" },
			{ "mix", "mix.exs" },
			{ "rebar3", "rebar.config" },
		}
	do
		local name, file = f[1], f[2]
		changes(name, file, function()
			(b.src / file):write "changed"
		end)
	end
end
