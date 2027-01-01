--!strict
-- Parses package URLs, https://github.com/package-url/purl-spec:
-- pkg:type/namespace/name@version?k=v&k=v#subpath
-- Version and subpath are dropped, because a purl only identifies a package here
local strings = require "../../../../builder/strings"
local urls = require "../../../../builder/fetch/urls"

export type Purl = { type: string, namespace: string, name: string, qualifiers: { [string]: string } }

local purl = {}

function purl.parse(text: string): Purl
	local kind, rest = text:match "^%s*[pP][kK][gG]:/*([^/]+)/(.-)%s*$"
	assert(kind and rest, `not a purl: {text}`)
	rest = strings.gsub(rest, "#.*$", "")
	local path, query = rest:match "^([^?]+)%??(.*)$"
	assert(path and query, `not a purl: {text}`)
	local segments: { string } = {}
	for segment in path:gmatch "[^/]+" do
		table.insert(segments, urls.decode(segment))
	end
	local name = table.remove(segments)
	assert(name, `not a purl: {text}`)
	local qualifiers: { [string]: string } = {}
	for _, pair in query:split "&" do
		local k, v = pair:match "^([^=]+)=(.*)$"
		if k and v then
			qualifiers[k] = urls.decode(v)
		end
	end
	return {
		type = kind,
		namespace = table.concat(segments, "/"),
		name = strings.gsub(name, "@.*$", ""),
		qualifiers = qualifiers,
	}
end

return purl
