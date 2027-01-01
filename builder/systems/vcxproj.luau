--!strict
-- Builds Visual Studio C/C++ projects without MSBuild. pkgs/vc/vcxproj2ninja translates all listed projects
-- into one build.ninja, including the link order from ProjectReference
local core = require "../core"
local types = require "../types"

type Build = types.Build
type Path = types.Path
type Texts = { [string]: string }
type Options = {
	root: string,
	projects: { string },
	exclude: { string },
	properties: Texts,
	install: Texts,
}
export type Item = { type: string, include: string, path: string, meta: Texts }

local vcxproj = {}

vcxproj.options = {
	projects = {
		default = {},
		doc = "the .vcxproj files to build, relative to the source root. A traversal .proj stands for what its Build target hands to <MSBuild>",
	},
	exclude = {
		default = {},
		doc = "project names (file stem) to leave out of what `projects` expands to",
	},
	properties = {
		default = {},
		type = "record",
		doc = "MSBuild global properties (Configuration, Platform and what the projects compute with property functions)",
	},
	install = {
		default = {},
		type = "record",
		doc = "ConfigurationType -> directory under the prefix, over {Application: bin, DynamicLibrary: bin, StaticLibrary: lib}",
	},
}

function vcxproj.workdir(b: Build): Path
	return b.build
end

local function tool(b: Build, o: Options, ...: string): string
	local options = b.json.object({
		{ "src", b.src.text },
		{ "build", b.build.text },
		{ "projects", o.projects },
		{ "exclude", o.exclude },
		{ "properties", o.properties },
	} :: { { any } })
	local program = core.tool_root(b, "vcxproj2ninja") / "share/vcxproj2ninja.py"
	return b.output { "python3", program, { ... }, input = b.json.encode(options) }
end

-- The evaluated properties and items of a project, for phases that replace one of its targets
function vcxproj.evaluate(b: Build, project: string): { props: Texts, items: { Item } }
	return b.json.decode(tool(b, b.spec.vcxproj, "evaluate", project))
end

function vcxproj.configure(b: Build, o: Options)
	for line in string.gmatch(tool(b, o, "ninja"), "[^\n]+") do
		b.log("project", line)
	end
end

function vcxproj.build(b: Build)
	b.run { "ninja -C ? -j?", b.build, b.njobs }
end

function vcxproj.install(b: Build, o: Options)
	local dirs: Texts = { Application = "bin", DynamicLibrary = "bin", StaticLibrary = "lib" }
	for _, p in b.json.read(b.build / "projects.json") do
		local dir = b.out / (o.install[p.kind] or dirs[p.kind])
		if p.kind ~= "StaticLibrary" then
			local output = b.path(p.output)
			output:copy(dir / output.name)
		end
		local implib = if p.implib then b.path(p.implib) else nil
		if implib and implib:exists() then
			implib:copy(b.out / "lib" / implib.name)
		end
	end
end

return vcxproj
