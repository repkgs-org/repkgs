--!strict
-- luau-host bundle.luau: turns a package output into a self-contained tree, the layout of upstream binary
-- tarballs that `prebuilt = true` unpacks. Libraries from other store paths are copied to lib/, and launchers
-- are replaced by their programs. nix/bundle.nix supplies the closure (exportReferencesGraph) and rejects
-- leftover references (allowedReferences = []). `repkgs bootstrap` publishes such trees for cpus without an
-- upstream binary
local host = require "./host"
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

local w = strings.words

local insert = table.insert

type Path = types.Path
type Dynamic = { needed: { string }, runpath: { string }, interp: string }

local LIBC = w "libc.so.6 libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1 libresolv.so.2 libutil.so.1"

local function dynamic(h: types.Host, f: Path): Dynamic
	local needed: { string }, runpath: { string } = {}, {}
	for _, line in strings.lines(h.output { "llvm-readelf -dW ?", f }) do
		local value = line:match "%[(.*)%]"
		if value and strings.has(line, "(NEEDED)") then
			insert(needed, value)
		elseif value and strings.has(line, "(RUNPATH)") then
			runpath = lists.concat(runpath, value:split ":")
		end
	end
	-- Libraries have no .interp. readelf then warns on stderr but still exits with 0
	local r = h.try { "llvm-readelf -p .interp ?", f }
	assert(r.code == 0, `llvm-readelf {f}: {r.err}`)
	local interp = string.match("\n" .. r.out, "\n%s*%[%s*%w+%]%s*([^\n]+)")
	return { needed = needed, runpath = runpath, interp = interp or "" }
end

-- Path to lib/ relative to `dir`: "", "/../lib" or "/../../lib"
local function rel_lib(root: Path, dir: Path): string
	if dir == root then
		return "/lib"
	end
	return if dir == root / "lib" then "" else `/{root:from(dir)}/lib`
end

-- Undoes launchers.luau: bin/x is the launcher, bin/.x the program and bin/.x.launch the record
local function remove_launchers(bin: Path)
	for _, record in bin:children() do
		local name = record.name:match "^%.(.*)%.launch$"
		if name then
			(bin / name):remove()
			record:remove();
			(bin / `.{name}`):move(bin / name)
		end
	end
end

return function(raw: any, _: { string })
	local h = host(raw) :: types.Host
	local a = h.json.read(h.env.NIX_ATTRS_JSON_FILE)
	local package, out = h.path(a.package), h.path(a.outputs.out)
	-- Foreign libraries may only come from here
	local closure = lists.without(
		lists.map(a.closure, function(p: any)
			return h.path(p.path)
		end),
		{ package }
	)
	package:copy(out);
	(out / "nix-support"):remove();
	(out / "lib/debug"):remove()
	remove_launchers(out / "bin")
	local lib = (out / "lib"):mkdir()

	local function find(soname: string): Path?
		for _, p in closure do
			if (p / "lib" / soname):exists() then
				return p / "lib" / soname
			end
		end
		return nil
	end

	local queue = lists.filter(out:files(), function(f: Path)
		return f:is_elf()
	end)

	-- Copies a foreign library into lib/ and queues it, because it may need more libraries
	local function take(f: Path, needed: string)
		local base = strings.basename(needed)
		-- Already resolved inside the tree, for example $ORIGIN/../lib/x
		local rest = needed:match "^%$ORIGIN(.*)$"
		if rest and h.path(f.parent.text .. rest):within(out) then
			return
		elseif table.find(LIBC, base) or strings.has(needed, "ld-linux") then
			return
		end
		local from, named_by_path = find(base), strings.has(needed, "/")
		if not from then
			assert(not named_by_path, `bundle: {f}: {needed} not in the closure`)
			return
		end
		local copy = lib / base
		if not copy:exists() then
			from:real():copy(copy)
			insert(queue, copy)
		end
		if named_by_path then
			h.run { "formatelf", "--replace-needed", needed, `$ORIGIN{rel_lib(out, f.parent)}/{base}`, f }
		end
	end

	local at = 1
	while queue[at] do
		local f = queue[at]
		at += 1
		if not strings.has(h.output { "llvm-readelf -lW ?", f }, "DYNAMIC") then
			continue
		end
		local d = dynamic(h, f)
		for _, needed in d.needed do
			take(f, needed)
		end
		local keep = lists.filter(d.runpath, function(dir: string)
			return not dir:match(string.rep("[%l%d]", 32) .. "%-")
		end)
		insert(keep, `$ORIGIN{rel_lib(out, f.parent)}`)
		h.run { "formatelf", "--set-rpath", table.concat(lists.unique(keep), ":"), f }
		-- The entry stub of our executables needs an interpreter relative to the binary. An absolute path lets
		-- the kernel load ld.so itself, and the stub then only hands over. The path is always /lib/<name>,
		-- although x86_64, loongarch64 and powerpc64le use /lib64 by convention
		if strings.starts(d.interp, "../") then
			local name = strings.basename(d.interp)
			h.run { "formatelf --set-interpreter /lib/? ?", name, f }
		end
	end
	h.log("bundle", `{#queue} ELF files`)
end
