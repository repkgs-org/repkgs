--!strict
-- Fetcher for nix/sources.nix: downloads the first of `urls` (the original URL, then its mirrors) that works
-- and unpacks it to $out
local dyn_drv = require "./dyn_drv"
local strings = require "../strings"
local types = require "../types"
local unpack = require "./unpack"

local w = strings.words

local function download(b: types.Build, urls: { string }, to: types.Path)
	for _, url in urls do
		-- --insecure is safe because the output hash is fixed. The sandbox has no CA certificates
		local options = w "--fail --location --silent --show-error --insecure --max-time 600 --proto =https,http"
		local r = b.try { "curl", options, "--output", to, url }
		if r.code == 0 then
			return
		end
		b.log("source", `{url}: {strings.trim(r.err)}`)
	end
	error(`no url answered: {table.concat(urls, " ")}`, 0)
end

return function(b: types.Build, a: dyn_drv.Args)
	local archive = b.cwd / "archive"
	download(b, strings.words(a.urls), archive)
	unpack(b, archive, b.path(a.out))
end
