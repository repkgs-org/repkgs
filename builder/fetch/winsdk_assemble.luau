--!strict
-- Unpacks the CRT and the Windows SDK into crt/{include,lib,redist} and sdk/{include,lib}/<version>/.
-- SDK headers include each other with inconsistent case, so clang gets a case-insensitive VFS overlay. lld-link
-- has no VFS and gets lowercase symlinks instead
local dyn_drv = require "./dyn_drv"
local lists = require "../lists"
local msi = require "./msi"
local types = require "../types"

type Build = types.Build
type Path = types.Path
type Payload = { file: string, kind: string, out: string }

local function assemble_crt(b: Build, payloads: { Payload }, work: Path, crt: Path)
	for _, p in payloads do
		if p.kind == "crt" then
			b.run { "bsdtar -xf ? -C ? Contents/VC", p.out, work }
		end
	end
	local vc = (work / "Contents/VC/Tools/MSVC"):children()[1]
	assert(vc, "windows-sdk: no Contents/VC/Tools/MSVC/<version> in the .vsix files")
	for _, name in { "include", "lib" } do
		(vc / name):copy(crt / name)
	end
	for _, dll in work:glob "Contents/VC/Redist/MSVC/*/*/Microsoft.VC*.{CRT,OpenMP}/*.dll" do
		dll:copy(crt / "redist" / dll.name)
	end
end

local function assemble_sdk(b: Build, payloads: { Payload }, work: Path, sdk: Path)
	-- 7zz expects the cabinets next to the .msi, under the names in its Media table
	local input = (work / "in"):mkdir()
	for _, p in payloads do
		if p.kind ~= "crt" then
			(input / p.file):link(p.out)
		end
	end
	for _, m in payloads do
		if m.kind ~= "msi" then
			continue
		end
		local tables, members = work / `{m.file}.t`, work / `{m.file}.x`
		b.output { "7zz x -y -o? ?", tables, input / m.file }
		for _, cab in msi.cabinets(tables) do
			b.output { "7zz x -y -o? ?", members, input / cab }
		end
		for _, f in msi.install_paths(tables) do
			local kind, rest = f.path:match "^Windows Kits/10/(%a+)/(.*)$"
			local member = members / f.id
			if (kind == "Include" or kind == "Lib") and rest and member:exists() then
				local to = sdk / kind:lower() / rest
				member:move(to)
			end
		end
	end
end

-- Lists each header directory as case-insensitive. Paths are relative to the overlay file, so that they stay
-- valid after the sysroot is merged from symlinks
local function vfs_overlay(b: Build, out: Path, dirs: { string }): string
	local roots: { any } = {}
	for _, d in dirs do
		for _, dir in lists.concat({ out / d }, (out / d):dirs()) do
			local rel = `../../{dir:from(out)}`
			local files = lists.filter(dir:children(), function(f)
				return f.kind == "file"
			end)
			local contents = lists.map(files, function(f): any
				return b.json.object {
					{ "name", f.name },
					{ "type", "file" },
					{ "external-contents", `{rel}/{f.name}` },
				}
			end)
			if #contents > 0 then
				table.insert(
					roots,
					b.json.object({ { "name", rel }, { "type", "directory" }, { "contents", contents } } :: { { any } })
				)
			end
		end
	end
	return b.json.encode(
		b.json.object({
			{ "version", 0 },
			{ "case-sensitive", "false" },
			{ "overlay-relative", "true" },
			{ "root-relative", "overlay-dir" },
			{ "roots", roots },
		} :: { { any } }),
		2
	)
end

-- etc/cc/ tells the cc wrapper how to use this libc. clang's MSVC driver derives the include and library paths
-- from the two roots, also for lld-link. The C++ standard library is part of the CRT
local function cc_files(b: Build, out: Path)
	local version = (out / "sdk/include"):children()[1]
	assert(version, "windows-sdk: no Include/<version> in the .msi files")
	local headers = `sdk/include/{version.name}`
	local etc = (out / "etc/cc"):mkdir()
	local include = { "crt/include", `{headers}/ucrt`, `{headers}/um`, `{headers}/shared` }
	local flags = {
		"-resource-dir=SYSROOT/lib/clang",
		"-rtlib=compiler-rt",
		"-fuse-ld=lld",
		"-Xmicrosoft-visualc-tools-root",
		"SYSROOT/crt",
		"-Xmicrosoft-windows-sdk-root",
		"SYSROOT/sdk",
		"-Xmicrosoft-windows-sdk-version",
		version.name,
		"-ivfsoverlay",
		"SYSROOT/etc/cc/vfs.yaml",
	}
	(etc / "include-dirs"):write(table.concat(include, "\n") .. "\n");
	(etc / "flags"):write(table.concat(flags, "\n") .. "\n");
	(etc / "vfs.yaml"):write(vfs_overlay(b, out, { "crt/include", headers }));
	(etc / "cxxflags"):write "\n"
end

return function(b: Build, a: dyn_drv.Args)
	local attrs = b.json.read(a.NIX_ATTRS_JSON_FILE)
	b.env.PATH = b.join_paths { `{attrs.seed}/bin`, `{attrs.sevenzip}/bin` }
	local out, work = b.path(attrs.outputs.out), (b.path(a.NIX_BUILD_TOP) / "w"):mkdir()
	assemble_crt(b, attrs.payloads, work, (out / "crt"):mkdir())
	assemble_sdk(b, attrs.payloads, work, (out / "sdk"):mkdir())
	out:make_writable();
	-- clang's MSVC driver appends "Include" and "Lib" as the Windows installer spells them
	(out / "sdk/Include"):link "include";
	(out / "sdk/Lib"):link "lib"
	cc_files(b, out)
	for _, f in out:files { "crt/lib/**", "sdk/lib/**" } do
		local lower = f.parent / f.name:lower()
		if not lower:exists() then
			lower:link(f.name)
		end
	end
end
