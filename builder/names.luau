--!strict
-- Library file names per platform, built from `ext` in nix/platforms.nix
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

type Path = types.Path
type Platform = types.Platform

local names = {}

-- What -l<name> finds: the import library on platforms that have them, otherwise the shared library
local function link_ext(p: Platform): string
	return p.ext.import or p.ext.shared
end

-- z gives libz.so, libz.dylib or libz.dll. z with version 1 gives libz.so.1, libz.1.dylib or libz-1.dll
function names.shlib(p: Platform, name: string, version: string?): string
	local v = if not version then "" elseif p.binfmt == "coff" then `-{version}` else `.{version}`
	return if p.binfmt == "elf" then `lib{name}{p.ext.shared}{v}` else `lib{name}{v}{p.ext.shared}`
end

function names.linklib(p: Platform, name: string): string
	return `lib{name}{link_ext(p)}`
end

-- The <name> of every lib<name> in `dir` that can be linked with -l
function names.linkable_libs(p: Platform, dir: Path): { string }
	local ext = link_ext(p)
	local libraries = lists.filter(dir:children(), function(e: Path)
		return strings.starts(e.name, "lib") and strings.ends(e.name, ext)
	end)
	return lists.map(libraries, function(e: Path)
		return e.name:sub(4, -#ext - 1)
	end)
end

return names
