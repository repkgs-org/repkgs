--!strict
-- Launchers for Windows, where PE has no RUNPATH and symlinks are not dependable. bin/foo.exe is a copy of
-- launch.exe, and PATH in its record lists the store directories with its DLLs, which also makes them visible
-- to Nix as references. The program moves to bin/.real/foo.exe and keeps its name, because LLVM's multi-call
-- tools (ld.lld, clang++) choose their mode by file name and not by argv[0]
local core = require "./core"
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

local insert = table.insert

type Build = types.Build
type Path = types.Path

-- DLLs of the OS have an import library in the toolchain: in lib/ for mingw, in um/ or ucrt/ of the SDK for
-- msvc
local function system_dll(sysroot: Path, name: string): boolean
	local stem = strings.cut_end(name, ".dll")
	return strings.starts(name, "api-ms-win-")
		or strings.starts(name, "ext-ms-")
		or (sysroot / `lib/lib{stem}.a`):exists()
		or #sysroot:glob(`sdk/lib/*/\{um,ucrt}/*/{stem}.lib`) > 0
end

-- Imported DLL names in lower case. Leaves out delay-loaded ones, which are optional and probed at run time
local function imports(b: Build, files: { Path }): { string }
	local out: { string } = {}
	for _, text in
		b.par(files, function(f: Path): string
			return b.output { "llvm-readobj --coff-imports ?", f }
		end)
	do
		for name in string.gmatch("\n" .. text, "\n[ \t]*Import {%s*Name: (%S+)") do
			insert(out, name:lower())
		end
	end
	return lists.unique(out)
end

-- Maps each DLL name to the directory of the real file. The first match in `dirs` wins
local function dll_dirs(dirs: { Path }): { [string]: Path }
	local out: { [string]: Path } = {}
	for _, dir in dirs do
		for _, e in dir:children() do
			local name = e.name:lower()
			if not out[name] and not strings.starts(name, ".") then
				local file = if e.kind == "link" then dir / e.target else e
				out[name] = (if file:exists() then file:real() else file).parent
			end
		end
	end
	return out
end

-- The directories of all DLLs that our files import, plus those the dependencies recorded for their own DLLs
-- (`dllDirs`). An import that neither they nor the OS provide is an undeclared dependency, so it fails here
-- instead of at run time
local function needed_dirs(b: Build, files: { Path }): { Path }
	local dirs = lists.map(files, function(f: Path)
		return f.parent
	end)
	-- Use the whole closure: linking libgit2 through pkg-config also links libssh2 from its Requires
	for _, d in b.deps do
		dirs = lists.concat(dirs, { d.root / "bin", d.root / "lib" })
	end
	-- The toolchain's runtime DLLs (libc++, libunwind)
	insert(dirs, b.platform.sysroot / "bin")
	local has = dll_dirs(lists.unique(dirs))
	local needed: { Path } = {}
	for _, name in imports(b, files) do
		if has[name] then
			insert(needed, has[name])
		elseif not system_dll(b.platform.sysroot, name) then
			error(`{name} is imported but neither the package, a dependency nor the OS provides it`, 0)
		end
	end
	for _, d in b.deps do
		needed = lists.concat(needed, lists.map(d.dllDirs or {}, b.path))
	end
	return lists.unique(needed)
end

-- `vars` go into every launch record
return function(b: Build, vars: { core.Var })
	local files = b.out:glob "**/*.{exe,dll,pyd}"
	local needed = needed_dirs(b, files)
	local foreign = lists.filter(needed, function(d: Path)
		return not strings.starts(d.text, b.out.text)
	end)
	local exes = lists.filter(files, function(f: Path)
		return strings.ends(f.name, ".exe")
	end)
	-- Replace aliases (ld.lld.exe -> lld.exe) with copies before any program moves. Otherwise they would name
	-- the launcher. The store holds no symlinks on Windows anyway
	for _, f in exes do
		if f.kind == "link" then
			local copy = f.parent / `{f.name}.tmp`
			f:real():copy(copy)
			f:remove()
			copy:move(f)
		end
	end

	local prepend: { string } = {}
	for _, var in vars do
		if var.name == "PATH" then
			prepend = var.value :: { string }
		end
	end
	local packages = table.concat(
		lists.map(foreign, function(d: Path)
			return d.parent.name
		end),
		" "
	)
	for _, f in exes do
		local dir = f.parent
		local others = lists.map(lists.without(needed, { dir }), tostring)
		local path = lists.concat(others, prepend)
		if #path == 0 and #vars == 0 then
			continue
		end
		-- The program moves out of its directory and no longer finds the DLLs next to it. Put that directory
		-- first on PATH, although the loader still searches System32 before it
		if #others < #needed then
			insert(path, 1, dir.text)
		end
		local rel = f:from(b.out)
		local real = dir / ".real" / f.name
		f:move(real)
		core.put_launcher(b, f, {
			env = lists.concat(vars, { { name = "PATH", how = "prepend", value = path } :: core.Var }),
			program = real,
			argv0 = "{argv0}", -- some programs read their name from the command line
		})
		b.log("launcher", `{rel}: PATH += {packages}`)
	end

	if #foreign > 0 then
		local file = b.out / "nix-support/exports.json"
		local own = if file:exists() then b.json.pairs(b.json.read(file)) else {}
		insert(own, { "dllDirs", lists.map(foreign, tostring) } :: { any })
		file:write(b.json.encode(b.json.object(own), 2))
	end
end
