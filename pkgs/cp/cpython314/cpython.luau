--!strict
local lists = require "@builder/lists"
local strings = require "@builder/strings"
local types = require "@builder/types"
local vcxproj = require "@builder/systems/vcxproj"

type Build = types.Build
type Path = types.Path

local cpython = {}

-- build-details.json (PEP 739) records the paths of the python that generated it, which is the build machine's
-- when cross compiling. Write our own paths, relative as with --relative-paths
function cpython.build_details(b: Build)
	local file = b.out:glob("lib/python3.*/build-details.json")[1]
	assert(file, "no lib/python3.*/build-details.json in the output")
	local py = file.parent.name
	local details = b.json.read(file)
	details.base_prefix = "../.."
	details.base_interpreter = `./bin/{py}`
	details.libpython = b.json.object {
		{ "dynamic", `./lib/lib{py}.so` },
		{ "dynamic_stableabi", "./lib/libpython3.so" },
		{ "link_extensions", details.libpython.link_extensions },
	}
	details.c_api.headers = `./include/{py}`
	details.c_api.pkgconfig_path = "./lib/pkgconfig"
	file:write(b.json.encode(details, 2))
end

-- PCbuild/python.props parses patchlevel.h with property functions, which vcxproj2ninja does not support. Pass
-- the same numbers as global properties
function cpython.properties(b: Build)
	local version = b.spec.version
	local major, minor, micro, suffix = version:match "^(%d+)%.(%d+)%.(%d+)(%w*)$"
	assert(major and minor and micro and suffix, `cpython: cannot read the version {version}`)
	local level_name, serial_text = suffix:match "^(%a+)(%d+)$"
	local level = if suffix == "" then 15 else ({ a = 10, b = 11, rc = 12 } :: { [string]: number })[level_name or ""]
	assert(level, `cpython: cannot read the version {version}`)
	local serial = tonumber(serial_text or "0") :: number
	local patch = tonumber(micro) :: number
	local hex = (tonumber(major) :: number) * 2 ^ 24 + (tonumber(minor) :: number) * 2 ^ 16 + patch * 2 ^ 8
	local computed: { { any } } = {
		{ "Configuration", "Release" },
		{ "Platform", "x64" },
		{ "PlatformToolset", "ClangCL" },
		{ "MajorVersionNumber", major },
		{ "MinorVersionNumber", minor },
		{ "MicroVersionNumber", micro },
		{ "ReleaseLevelName", suffix },
		{ "_ReleaseLevel", "" },
		{ "ReleaseSerial", `{serial}` },
		{ "ReleaseLevelNumber", `{level}` },
		{ "PythonVersionHex", string.format("%d", hex + level * 16 + serial) },
		{ "Field3Value", `{serial + level * 10 + patch * 1000}` },
		{ "OverrideVersion", version },
		{ "PySourcePath", `{b.src}/` },
		{ "Py_OutDir", `{b.build}/out` },
		{ "Py_IntDir", `{b.build}/obj` },
		{ "IncludeSSL", "false" },
		{ "IncludeTkinter", "false" },
		{ "IncludeTests", "false" },
		{ "IncludeCTypes", "false" },
		{ "IncludeUwp", "false" },
	}
	-- The package's own properties override the computed ones
	local given = b.json.pairs(b.spec.vcxproj.properties)
	b.spec.vcxproj.properties = b.json.object(lists.concat(computed, given))
end

-- Resolves a path from a project file
local function in_pcbuild(b: Build, path: string): Path
	local text = strings.replace(path, "\\", "/")
	return if strings.starts(text, "/") then b.path(text) else b.src / "PCbuild" / text
end

-- _freeze_module.vcxproj builds _freeze_module.exe and runs it on its <None> and <GetPath> items. We run
-- Programs/_freeze_module.py with the build machine's python instead, as PCbuild does for ARM64. The python
-- versions must match, because the headers contain marshal data
function cpython.frozen_modules(b: Build)
	local modules = lists.filter(vcxproj.evaluate(b, "PCbuild/_freeze_module.vcxproj").items, function(item)
		return (item.type == "None" or item.type == "GetPath") and item.meta.ModName ~= nil
	end)
	b.log("freeze", `{#modules} modules with the build python`)
	for _, m in modules do
		local out = in_pcbuild(b, m.meta.OutFile)
		out.parent:mkdir()
		b.run { "python3", b.src / "Programs/_freeze_module.py", m.meta.ModName, m.path, out }
	end
end

-- Replaces the _EnsureZlibH targets of zlib-ng.vcxproj, which generate zlib.h and zlib-ng.h without a symbol
-- prefix
function cpython.zlib_ng_headers(b: Build)
	local props = vcxproj.evaluate(b, "PCbuild/zlib-ng.vcxproj").props
	local dir = in_pcbuild(b, props.GeneratedZlibNgDir):mkdir()
	for _, header in { "zlib", "zlib-ng" } do
		local text = b.path(`{props.zlibNgDir}/{header}.h.in`):read();
		(dir / `{header}.h`):write(strings.replace(text, "@ZLIB_SYMBOL_PREFIX@", ""))
	end
end

-- Arranges the files like the official installer (PC/layout): python.exe and python3*.dll at the root,
-- extension modules in DLLs, the stdlib in Lib, headers in include, import libraries in libs
function cpython.windows_layout(b: Build)
	local libs = (b.out / "libs"):mkdir()
	for _, f in b.out:glob "lib/*.lib" do
		f:move(libs / f.name)
	end
	(b.out / "lib"):remove();
	(b.src / "Lib"):copy(b.out / "Lib");
	(b.out / "Lib/test"):remove()
	for _, cache in b.out:glob("Lib/**/__pycache__", "any") do
		cache:remove()
	end
	(b.src / "Include"):copy(b.out / "include");
	(b.src / "PC/pyconfig.h"):copy(b.out / "include")
end

return cpython
