--!strict
-- Installs a GHC bindist into $out: upstream's for ghc-bootstrap, hadrian's for ghc
local implant = require "./implant"
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

local w = strings.words

type Build = types.Build
type Path = types.Path

-- Finds the prefix from the script's location. Only uses sh builtins, because PATH may be empty
local TOP = '#!/bin/sh\ntop=$(cd "${0%/*}/.." && pwd)'

local ghc = {}

ghc.TOOLCHAIN = w [[
	CC=cc CXX=c++ LD=ld AR=ar RANLIB=ranlib STRIP=llvm-strip NM=llvm-nm OBJDUMP=llvm-objdump LLC=llc
	OPT=opt LLVMAS=clang
]]

-- Applies {from, to} pairs to each file
local function rewrite(files: { Path }, pairs: { { string } })
	for _, f in files do
		local text = f:read()
		for _, p in pairs do
			text = strings.replace(text, p[1], p[2])
		end
		f:write(text)
	end
end

local function scripts(b: Build): { Path }
	return lists.filter((b.out / "bin"):children(), function(f: Path)
		return f.kind == "file"
	end)
end

-- The package db expects gmp, libffi, curses and Debian's libnuma on the default search path. Add our lib
-- directories, then rebuild the cache
local function close_db(b: Build, db: Path)
	local USED_BY: { [string]: string } = { gmp = "ghc-bignum", libffi = "rts", numactl = "rts", ncurses = "terminfo" }
	for library, user in USED_BY do
		local providers = lists.filter(b.deps, function(d: types.Dep)
			return d.name == library
		end)
		for _, f in if #providers > 0 then db:glob(`{user}-*.conf`) else {} do
			local lines = lists.map(string.split(f:read(), "\n"), function(line: string)
				local field, rest = line:match "^(library%-dirs:)(.*)$"
				if not field then
					field, rest = line:match "^(dynamic%-library%-dirs:)(.*)$"
				end
				return if field then `{field} {providers[1].root}/lib{rest}` else line
			end)
			f:write(table.concat(lines, "\n"))
		end
	end
	b.run { b.out / "bin/ghc-pkg", "recache" }
end

-- Expects the unpacked bindist in b.cwd
function ghc.install(b: Build)
	b.run { "sh ./configure --prefix=? ?", b.out, ghc.TOOLCHAIN }
	b.run "make install"
	-- The wrappers in bin/ contain $out
	rewrite(scripts(b), { { "#!/bin/sh", TOP }, { b.out.text, "$top" } })
	local dbs = b.out:dirs "lib/ghc-*/lib/package.conf.d"
	assert(dbs[1], "no lib/ghc-*/lib/package.conf.d in the bindist")
	close_db(b, dbs[1])
end

-- Expects Debian's unpacked .deb in b.cwd, for platforms without an upstream bindist
function ghc.install_deb(b: Build)
	local usr = b.cwd / "usr"
	(usr / "lib/ghc/lib/package.conf.d"):remove() -- a link to /var
	-- ghc-pkg runs below, before finish. It needs interpreter and RUNPATH now, and finish adds the stub later
	implant(b, b.src / "usr");
	(b.out / "lib"):mkdir();
	(usr / "lib/ghc"):copy(b.out / "lib/ghc");
	(usr / "bin"):copy(b.out / "bin")
	local lib = b.out / "lib/ghc/lib"
	local db = lib / "package.conf.d"
	(b.cwd / "var/lib/ghc/package.conf.d"):copy(db)
	rewrite(db:glob "*.conf", { { "/usr/lib/ghc/lib", "${pkgroot}" } })

	-- Replace Debian's tool names (x86_64-linux-gnu-gcc, /usr/bin/x86_64-linux-gnu-ld, llc-21) with ours
	local settings = lib / "settings"
	local text = settings:read()
	for _, p in
		{
			{ '"[^"]*%-gcc"', '"cc"' },
			{ '"[^"]*%-g%+%+"', '"c++"' },
			{ '"[^"]*%-ld"', '"ld"' },
			{ '"[^"]*%-ar"', '"ar"' },
			{ '"[^"]*%-ranlib"', '"ranlib"' },
			{ '"llc%-%d+"', '"llc"' },
			{ '"opt%-%d+"', '"opt"' },
			{ '"clang%-%d+"', '"clang"' },
		}
	do
		text = strings.gsub(text, p[1], p[2])
	end
	settings:write(text)
	rewrite(scripts(b), { { "#!/bin/bash", TOP }, { "/usr/lib/ghc", "$top/lib/ghc" }, { '"/usr/bin"', '"$top/bin"' } })
	close_db(b, db)
end

return ghc
