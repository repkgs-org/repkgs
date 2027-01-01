--!strict
local build_cache = require "@builder/build_cache"
local core = require "@builder/core"
local ghc_bindist = require "@builder/ghc_bindist"
local lists = require "@builder/lists"
local types = require "@builder/types"

type Build = types.Build

local ghc = {}

local function flavour(b: Build): string
	local debug_info = if b.spec.debug then "+debug_info" else ""
	return `--flavour=release+no_profiled_libs+split_sections{debug_info}`
end

local function hadrian(b: Build, target: string)
	local flags = b.spec.cabal.flags
	local bin = b.output { "cabal list-bin --project-dir=?/hadrian ? exe:hadrian", b.src, flags, cwd = b.src }
	b.run {
		{ bin, "--directory", b.src, `-j{b.njobs}`, "--docs=none" },
		{ flavour(b), target },
		cwd = b.src,
	}
end

function ghc.configure(b: Build)
	local ffi = core.dep_root(b, "libffi", "ghc links it")
	local gmp = core.dep_root(b, "gmp", "ghc links it")
	local curses = core.dep_root(b, "ncurses", "ghc links it")
	b.run {
		{ "sh", "./configure", `--prefix={b.out}`, "--with-system-libffi" },
		{ `--with-ffi-includes={ffi}/include`, `--with-ffi-libraries={ffi}/lib` },
		{ `--with-gmp-includes={gmp}/include`, `--with-gmp-libraries={gmp}/lib` },
		{ `--with-curses-includes={curses}/include/ncursesw`, `--with-curses-libraries={curses}/lib` },
		-- autoreconf would need automake for aclocal. AC_PATH_PROG accepts only an absolute path
		{ "GHC=ghc", `AutoreconfCmd={b.tool "autoconf"}` },
		ghc_bindist.TOOLCHAIN,
		cwd = b.src,
	}
end

-- Keeps _build in jigd. The key leaves out $out, which changes with every recipe edit but only matters once the
-- bindist is configured
function ghc.build(b: Build)
	local dir = b.src / "_build"
	local args = lists.concat({ flavour(b) }, b.spec.cabal.flags, ghc_bindist.TOOLCHAIN)
	local key = build_cache.source_key(b, "hadrian", args, true)
	b.log("hadrian-cache", if build_cache.restore_dir(b, key, dir) then "restored" else "cold")
	hadrian(b, "binary-dist-dir")
	build_cache.store_dir(b, key, dir)
end

function ghc.install(b: Build)
	local bindist = b.src:dirs("_build/bindist/ghc-*")[1]
	assert(bindist, "hadrian made no _build/bindist/ghc-*")
	b.cwd = bindist
	ghc_bindist.install(b)
end

return ghc
