--!strict
local strings = require "@builder/strings"
local types = require "@builder/types"

type Build = types.Build

local icu = {}

-- --with-cross-build expects the build tree of a native ICU, for its data tools. We imitate one with links to
-- the installed tools and the two config files that the data Makefiles include
function icu.cross_buildroot(b: Build)
	local native = b.tool("icupkg").parent.parent
	local root = b.top / "native-icu"
	local config, bin = (root / "config"):mkdir(), (root / "bin"):mkdir();
	(root / "lib"):mkdir()
	for _, f in (native / "bin"):children() do
		(bin / f.name):link(f)
	end
	(config / "icucross.mk"):write(table.concat({
		`CROSS_ICU_VERSION={b.spec.version}`,
		"TOOLEXEEXT=",
		"TOOLBINDIR=$(cross_buildroot)/bin",
		"TOOLLIBDIR=$(cross_buildroot)/lib",
		"INVOKE=",
		"PKGDATA_INVOKE=",
	}, "\n"));
	-- Must be empty. Otherwise CURR_FULL_DIR is set and data/Makefile reads .res files from the native tree
	-- instead of the ones it just built
	(config / "icucross.inc"):write ""
end

-- These files are for building ICU data packages against this install and contain the prefix. Make it relative
-- to the including Makefile
function icu.relative_prefix(b: Build)
	local top = "$(abspath $(dir $(lastword $(MAKEFILE_LIST)))../../..)"
	for _, f in b.out:glob "lib/icu/*/Makefile.inc" do
		local text = strings.replace(f:read(), `prefix = {b.out}`, `prefix = {top}`)
		text = strings.gsub("\n" .. text, "\nSHELL = [^\n]*", "\nSHELL = /bin/sh", 1)
		f:write(text:sub(2))
	end
	for _, f in b.out:glob "lib/icu/*/pkgdata.inc" do
		local text = f:read()
		for _, before in { "-I", "-install_name ", "-rpath," } do
			text = strings.replace(text, `{before}{b.out}/`, `{before}$(prefix)/`)
		end
		f:write(text)
	end
end

return icu
