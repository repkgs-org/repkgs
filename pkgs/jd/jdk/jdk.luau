--!strict
local core = require "@builder/core"
local strings = require "@builder/strings"
local types = require "@builder/types"

local w = strings.words

type Build = types.Build

local jdk = {}

-- OpenJDK has its own configure wrapper, which needs bash
function jdk.configure(b: Build)
	-- jdk.jpackage uses std::nothrow without including <new>, which libstdc++ and older libc++ pulled in
	-- indirectly. All of jpackage includes tstrings.h
	local header = b.src / "src/jdk.jpackage/share/native/common/tstrings.h"
	header:replace("#include <string>", "#include <new>\n#include <string>")
	local cross: { string } = {}
	if b.platform.cross then
		cross = {
			`--openjdk-target={b.platform.gnuTriple}`,
			`--with-build-jdk={core.tool_root(b, "jdk")}`,
			`BUILD_CC={b.env.CC_FOR_BUILD}`,
			`BUILD_CXX={b.env.CXX_FOR_BUILD}`,
		}
	end
	b.run {
		{ "bash", "configure" },
		cross,
		`--prefix={b.out}`,
		`--with-boot-jdk={b.tool("java").parent.parent}`,
		w "--with-toolchain-type=clang --enable-headless-only",
		w "--disable-warnings-as-errors --disable-precompiled-headers",
		w "--with-native-debug-symbols=internal --with-stdc++lib=dynamic",
		w "--with-zlib=system --with-libpng=system --with-freetype=system",
		w "--with-giflib=bundled --with-libjpeg=bundled --with-lcms=bundled --with-harfbuzz=bundled",
		`--with-cups-include={core.dep_root(b, "cups-headers", "cups")}/include`,
		`--with-fontconfig-include={core.dep_root(b, "fontconfig-headers", "fontconfig")}/include`,
		`--with-jobs={b.njobs}`,
		w "--with-version-build=1 --with-version-pre= --with-version-opt=pkgs --with-vendor-name=pkgs",
		-- Fixed timestamps and user for reproducibility. `jar --date` rejects anything before
		-- 1980-01-01T00:00:02Z, because DOS time has a 2 s granularity. That is two seconds after
		-- SOURCE_DATE_EPOCH
		w "--with-source-date=315532802 --with-hotspot-build-time=1980-01-01T00:00:02",
		"--with-build-user=pkgs",
	}
end

function jdk.build(b: Build)
	b.run { "make images JOBS=? LOG=info", b.njobs }
end

function jdk.install(b: Build)
	local image = b.src:glob("build/*/images/jdk", "any")[1]
	assert(image, "no build/*/images/jdk")
	b.out:mkdir()
	for _, name in w "bin conf include jmods lib release" do
		(image / name):copy(b.out / name)
	end
end

return jdk
