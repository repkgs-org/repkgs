--!strict
-- The plan as JSON, printed by `check --json` and read by `apply --plan`. It may be edited in between
local strings = require "../../../../builder/strings"
local lists = require "../../../../builder/lists"
local pipeline = require "./pipeline"
local types = require "../../../../builder/types"

local w = strings.words

type Build = types.Build

local plan = {}

local FIELDS = w "name file from to note line candidate pin sources"

local SOURCE = w "key url unpack"
local CANDIDATE = w "version date tag url sha256"

function plan.encode(b: Build, packages: { pipeline.Package }): string
	return b.json.encode(
		lists.map(packages, function(p: pipeline.Package): any
			local entry: any = {
				name = p.name,
				file = p.file.text,
				from = p.from,
				to = p.to,
				note = p.note,
				line = p.line,
				candidate = if p.candidate then b.json.record(p.candidate, CANDIDATE) else nil,
				pin = p.new_pin,
				sources = if p.sources
					then lists.map(p.sources, function(s): any
						return b.json.record(s, SOURCE)
					end)
					else nil,
			}
			return b.json.record(entry, FIELDS)
		end),
		2
	)
end

-- Reads the packages from the tree again and adds the decisions from the plan
function plan.decode(b: Build, text: string): { pipeline.Package }
	local entries: { any } = b.json.decode(text)
	return lists.map(entries, function(entry): any
		local p: any = pipeline.package(b, b.path(entry.file))
		p.from, p.to, p.note, p.line = entry.from, entry.to, entry.note, entry.line
		p.candidate, p.new_pin, p.sources = entry.candidate, entry.pin, entry.sources
		return p
	end)
end

return plan
