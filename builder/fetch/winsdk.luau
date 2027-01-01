--!strict
-- Producer for fetch.windowsSdk: selects packages from the Visual Studio manifest like xwin does. It takes the
-- newest CRT (.vsix) and the newest Windows 11 SDK (.msi and .cab).
-- Only the inside of an .msi says which cabinets it needs, so all of them are downloaded
local dyn_drv = require "./dyn_drv"
local lists = require "../lists"
local strings = require "../strings"
local types = require "../types"

type Payload = { file: string, url: string, sha256: string, kind: string }

local ARCH: { [string]: string } = { x86_64 = "x64", aarch64 = "arm64" }

local MSIS = {
	"Windows SDK Desktop Headers x86",
	"Windows SDK Desktop Headers {arch}",
	"Windows SDK Desktop Libs {arch}",
	"Windows SDK OnecoreUap Headers x86",
	"Windows SDK OnecoreUap Headers {arch}",
	"Windows SDK for Windows Store Apps Headers",
	"Windows SDK for Windows Store Apps Headers OnecoreUap",
	"Windows SDK for Windows Store Apps Libs",
	"Universal CRT Headers Libraries and Sources",
}

local function older(a: string, b: string): boolean
	local x, y = a:split ".", b:split "."
	for i = 1, math.min(#x, #y) do
		local m, n = tonumber(x[i]) or 0, tonumber(y[i]) or 0
		if m ~= n then
			return m < n
		end
	end
	return #x < #y
end

local function newest(versions: { string }, what: string): string
	table.sort(versions, older)
	return assert(versions[#versions], `windows-sdk: no {what} in the manifest`)
end

return function(b: types.Build, a: dyn_drv.Args)
	local arch = ARCH[a.arch]
	assert(arch, `windows-sdk: Microsoft ships no {a.arch} SDK`)
	local by_id: { [string]: any } = {}
	local sdks: { string } = {}
	for _, p in b.json.read(a.manifest).packages do
		if p.language == nil and not by_id[p.id] then
			by_id[p.id] = p
			local sdk = p.id:match "^Win11SDK_([%d.]+)$"
			if sdk then
				table.insert(sdks, sdk)
			end
		end
	end
	local function package(id: string): any
		return assert(by_id[id], `windows-sdk: no package {id} in the manifest`)
	end

	local crts: { string } = {}
	for id in package("Microsoft.VisualStudio.Product.BuildTools").dependencies do
		local crt = id:match "^Microsoft%.VisualStudio%.Component%.VC%.([%d.]+)%.x86%.x64$"
		if crt then
			table.insert(crts, crt)
		end
	end
	local crt = newest(crts, "VC CRT")
	local crt_arch = if arch == "arm64" then "ARM64" else arch
	-- Microsoft's IDs are inconsistent: x64.Desktop but ARM64.Desktop, and Redist.X64 but Redist.ARM64
	local parts = { "Headers", `{crt_arch}.Desktop`, `{crt_arch}.Store`, `Redist.{arch:upper()}` }
	local vsix = lists.map(parts, function(part): Payload
		local p = package(`Microsoft.VC.{crt}.CRT.{part}.base`).payloads[1]
		return { file = p.fileName, url = p.url, sha256 = p.sha256, kind = "crt" }
	end)

	local sdk_id = `Win11SDK_{newest(sdks, "Win11 SDK")}`
	local sdk = lists.map(package(sdk_id).payloads, function(p: any): Payload
		local file = strings.basename(strings.replace(p.fileName, "\\", "/"))
		return { file = file, url = p.url, sha256 = p.sha256, kind = "cab" }
	end)
	local msis = lists.map(MSIS, function(name): Payload
		local file = `{strings.replace(name, "{arch}", arch)}-x86_en-us.msi`
		for _, p in sdk do
			if p.file == file then
				return { file = file, url = p.url, sha256 = p.sha256, kind = "msi" }
			end
		end
		error(`windows-sdk: no {file} in {sdk_id}`, 0)
	end)
	local cabs = lists.filter(sdk, function(p)
		return strings.ends(p.file, ".cab")
	end)

	local fetched = dyn_drv.fetchurls(b, lists.concat(vsix, msis, cabs))
	b.log("windowsSdk", `CRT {crt}, {sdk_id} for {arch}`)
	local payloads = lists.map(fetched, function(f): any
		return b.json.record(f, { "file", "kind", "out" })
	end)
	dyn_drv.collect(
		b,
		a,
		`windows-sdk-{a.arch}`,
		{},
		lists.concat(dyn_drv.drvs(fetched), { a.sevenzip_drv }),
		{ producer = "winsdk_assemble", attrs = { { "sevenzip", a.sevenzip }, { "payloads", payloads } } }
	)
end
