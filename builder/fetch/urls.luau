--!strict
-- Parses absolute URLs and normalises them like the WHATWG URL standard, except for IDNA
local strings = require "../strings"
local urls = {}

export type Url = { scheme: string, host: string, port: string, path: string, query: string }

local DEFAULT_PORT: { [string]: string } = { https = "443", http = "80", ftp = "21" }

-- Percent-encodes every character that matches the pattern class `chars`
function urls.escape(text: string, chars: string): string
	return strings.gsub(text, chars, function(c: string)
		return string.format("%%%02X", string.byte(c))
	end)
end

-- Resolves `.` and `..`. A trailing one leaves a trailing slash
local function resolve(path: string): string
	local out: { string } = {}
	local parts = path:split "/"
	for i, part in parts do
		if part == ".." then
			table.remove(out)
		elseif part ~= "." then
			table.insert(out, part)
			continue
		end
		if i == #parts then
			table.insert(out, "")
		end
	end
	return "/" .. table.concat(out, "/")
end

function urls.parse(url: string): Url
	local scheme, rest = url:match "^(%a[%w+.-]*)://(.*)$"
	assert(scheme and rest, `no absolute URL: {url}`)
	scheme = scheme:lower()
	rest = strings.gsub(rest, "#.*$", "")
	local authority, path, query = rest:match "^([^/?]*)/?([^?]*)%??(.*)$"
	assert(authority and path and query, `no absolute URL: {url}`)
	local host, port = string.match(strings.gsub(authority, "^.*@", ""), "^(.-):?(%d*)$")
	assert(host and host ~= "" and port, `no host in {url}`)
	return {
		scheme = scheme,
		host = host:lower(),
		port = if port == DEFAULT_PORT[scheme] then "" else port,
		path = urls.escape(resolve(path), '[%c "<>`{}\x80-\xFF]'),
		query = urls.escape(query, "[%c \"<>'\x80-\xFF]"),
	}
end

function urls.decode(text: string): string
	return strings.gsub(text, "%%(%x%x)", function(hex: string)
		return string.char(tonumber(hex, 16) :: number)
	end)
end

return urls
