--!strict
local core = require "@builder/core"
local lists = require "@builder/lists"
local strings = require "@builder/strings"
local types = require "@builder/types"

local w = strings.words

type Build = types.Build
type Path = types.Path

local perl = {}

-- perl-cross has one patch set per perl release. For a point release it does not know yet, use the previous
-- one's
local function cross_patchset(b: Build)
	local diffs = b.src / "cnf/diffs"
	local want = diffs / `perl5-{b.spec.version}`
	if want:exists() then
		return
	end
	local line = strings.gsub(want.name, "%d+$", "") -- perl5-5.42.
	local have: Path?, newest = nil, -1
	for _, d in diffs:children() do
		local patch = if strings.starts(d.name, line) then tonumber(d.name:sub(#line + 1)) else nil
		if patch and patch > newest then
			have, newest = d, patch
		end
	end
	assert(have, `perl-cross has no patchset {line}*`):copy(want)
end

-- perl's Configure is not autoconf, and perl-cross adds cross support to it. With -Duserelocatableinc, perl
-- finds @INC relative to its binary
function perl.configure(b: Build)
	b.cwd = b.src;
	(b.src / "config.over"):write [[
osvers="gnulinux"
myuname="pkgs"
myhostname="pkgs"
cf_by="pkgs"
cf_time="1970-01-01"
]]
	local zlib = core.dep_root(b, "zlib", "Compress::Raw::Zlib links it");
	(b.src / "cpan/Compress-Raw-Zlib/config.in"):write(table.concat({
		"BUILD_ZLIB = False",
		`INCLUDE = {zlib}/include`,
		`LIB = {zlib}/lib`,
		"OLD_ZLIB = False",
		"GZIP_OS_CODE = AUTO_DETECT",
		"USE_ZLIB_NG = False",
		`ZLIB_INCLUDE = {zlib}/include`,
		`ZLIB_LIB = {zlib}/lib`,
		"",
	}, "\n"))
	-- perl finds @INC from $^X, which is argv[0] unless it can ask the OS. Configure's probes for that fail
	-- here: the Linux one runs `ls -l /proc/self/exe` and expects "/ls", but our ls is .coreutils, and the
	-- macOS one cannot run
	local self_exe: { string } = {}
	if b.platform.os == "linux" then
		self_exe = { "-Dd_procselfexe=define", '-Dprocselfexe="/proc/self/exe"' }
	elseif b.platform.os == "macos" then
		self_exe = { "-Dusensgetexecutablepath=define" }
	end
	-- Installed scripts look up perl on PATH, and finish's launchers bind them to this one
	local common = lists.concat(
		{ `-Dprefix={b.out}`, "-Dcc=cc", "-Uinstallusrbinperl", "-Dinstallstyle=lib/perl5", "-Duserelocatableinc" },
		self_exe,
		{ "-Dstartperl=#!/usr/bin/env perl", "-Dperlpath=perl", `-Dman1dir={b.out}/share/man/man1` },
		{ `-Dman3dir={b.out}/share/man/man3`, "-Accflags=-D_GNU_SOURCE -fno-strict-aliasing" }
	)
	if not b.platform.cross then
		b.run { "? ./Configure -des ?", b.env.CONFIG_SHELL, common }
		return
	end
	b.path(b.env.PERL_CROSS):real():copy(b.cwd)
	b.run { "patch -p1 -F0 -i ?", b.env.PERL_CROSS_PATCH }
	cross_patchset(b)
	b.run {
		{ b.env.CONFIG_SHELL, "./configure", `--target={b.platform.gnuTriple}`, "--host-cc=cc-build" },
		-- Errno_pm.PL and h2ph parse the target's C headers there
		`--sysroot={b.env.PERL_SYSROOT}`,
		common,
		env = {
			AR = "llvm-ar",
			RANLIB = "llvm-ranlib",
			READELF = "llvm-readelf",
			OBJDUMP = "llvm-objdump",
			NM = "llvm-nm",
		},
	}
end

-- Removes foreign store paths, together with the -I, -L or --sysroot= before and the blank after them
local function without_foreign(text: string, own: string): string
	local out, at = {}, 1
	while true do
		local from, to, name = text:find("/nix/store/([^'\" ]+) ?", at)
		if not (from and to and name) then
			break
		end
		if strings.starts(name, own) then
			-- The same word may contain a foreign path later on
			to = from + #"/nix/store/" - 1
			table.insert(out, text:sub(at, to))
		else
			local before = text:sub(at, from - 1)
			for _, flag in w "%-I$ %-L$ %-%-sysroot=$" do
				before = strings.gsub(before, flag, "")
			end
			table.insert(out, before)
		end
		at = to + 1
	end
	return table.concat(out) .. text:sub(at)
end

-- Config.pm and related files record the seed's tools, the sysroot and dependency directories, which would
-- become runtime references. Keep only the names of tools and drop other foreign store paths
function perl.scrub(b: Build)
	local heavy = b.out:glob("lib/perl5/5.*/*/Config_heavy.pl")[1]
	assert(heavy, "no Config_heavy.pl in the output")
	-- With -Duserelocatableinc, perl writes its own paths as `.../..`. Configure still records the literal
	-- prefix in config_args and initialinstalllocation, so rewrite those the same way
	for _, name in w "Config.pm Config_heavy.pl CORE/config.h" do
		local f = heavy.parent / name
		local text = without_foreign(core.tools_by_name(f:read()), b.out.name)
		f:write(strings.replace(text, b.out, ".../.."))
	end
	for _, line in heavy:lines() do
		if strings.has(line, "/nix/store/") and not strings.has(line, b.out.text) then
			error(`Config_heavy.pl still names foreign store paths: {line}`, 0)
		end
	end
end

return perl
