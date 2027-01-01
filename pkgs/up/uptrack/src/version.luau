--!strict
-- Normalises and compares versions. One comparison covers semver, PEP 440 and distribution versions: numbers
-- compare as numbers, pre-release words sort before the release and other words after it (1.0rc1 < 1.0 == 1.0.0
-- < 1.0.post1 < 1.0.1)
local lists = require "../../../../builder/lists"
local strings = require "../../../../builder/strings"

local w = strings.words

local version = {}

local PRE = w "dev pre preview alpha a beta b rc c DEV PRE ALPHA BETA RC"

-- Extracts the version from tags such as v1.2, release-1.2, jq-1.8.2, curl-8_1_0, R_2_7_2, llvmorg-21.1.8 and
-- 1.0.23-RELEASE
function version.from_tag(tag: string): string
	-- A suffix like "-RELEASE" would sort above the same version without it
	local bare, word = tag:match "^(.*)[-_.](%a+)$"
	if bare and word and table.find(w "release final stable ga", word:lower()) then
		tag = bare
	end
	-- Strip `name-` first. Names can contain digits: pcre2-10.44, bun-v1.4.2
	local at, after = 1, 1
	while true do
		local next = tag:match("^%a%w*%-()", after) :: any
		if not next then
			break
		end
		after = next
		if tag:match("^[vV]?%d", after) then
			at = after
		end
	end
	-- Then strip a prefix of letters: v4.0.6, go1.25, R_2_7_2. In v3_4_10, `v3_` must not count as a name
	local digits = tag:match("^%a+[._]?()%d", at) :: any
	local v = tag:sub(digits or at)
	if v:match "^%d+_%d" then
		return strings.replace(v, "_", ".")
	elseif v:match "^%d+%-[%d%-]*%d$" and not strings.has(v, "--") then
		return strings.gsub(v, "-", ".")
	end
	return v
end

-- `class` is 0 for a pre-release word, 1 for a missing component, 2 for another word and 3 for a number
type Rank = { class: number, value: any }
local ABSENT: Rank = { class = 1, value = 0 }
local ZERO: Rank = { class = 3, value = 0 }

-- Ignores build metadata (+…)
local function ranks(v: string): { Rank }
	local text = strings.gsub(strings.gsub(v, "^[vV](%d)", "%1"), "%+.*$", "")
	local out: { Rank } = {}
	for run in text:gmatch "%w+" do
		local at = 1
		while at <= #run do
			local part = run:match("^%d+", at) or run:match("^%a+", at) :: string
			at += #part
			local number, pre = tonumber(part, 10), table.find(PRE, part)
			table.insert(
				out,
				if number and part:match "^%d"
					then { class = 3, value = number }
					elseif pre then { class = 0, value = pre }
					else { class = 2, value = part }
			)
		end
	end
	return out
end

function version.is_prerelease(v: string): boolean
	return lists.any(ranks(v), function(r)
		return r.class == 0
	end)
end

-- Returns -1, 0 or 1. A missing component counts as 0 next to a number (1.0 == 1.0.0). Otherwise it sorts
-- between pre-release words and other words (1.0rc1 < 1.0 < 1.0post1)
function version.cmp(a: string, b: string): number
	local ra, rb = ranks(a), ranks(b)
	for i = 1, math.max(#ra, #rb) do
		local x, y = ra[i] or ABSENT, rb[i] or ABSENT
		if x.class == 1 and y.class == 3 then
			x = ZERO
		elseif y.class == 1 and x.class == 3 then
			y = ZERO
		end
		if x.class ~= y.class then
			return if x.class < y.class then -1 else 1
		elseif x.value ~= y.value then
			return if x.value < y.value then -1 else 1
		end
	end
	return 0
end

function version.max(versions: { string }): string?
	local best: string? = nil
	for _, v in versions do
		if not best or version.cmp(v, best) > 0 then
			best = v
		end
	end
	return best
end

-- Ranges look like ">=1.2,<2", "==3.12.*" or "!=4.0". nil allows everything
function version.satisfies(v: string, range: string?): boolean
	for _, clause in string.split(range or "", ",") do
		local text = strings.trim(clause)
		if text == "" then
			continue
		end
		local op = text:match "^[<>=!]=" or text:match "^[<>]" or ""
		local operand = text:match("^%s*(.*)$", #op + 1) :: string
		local base = operand:match "^(.+)%.%*$"
		local below = base ~= nil and (v == base or strings.starts(v, base .. "."))
		local r = if below then 0 else version.cmp(v, base or operand)
		local ok = if op == "!="
			then r ~= 0
			elseif op == ">" then r > 0
			elseif op == ">=" then r >= 0
			elseif op == "<" then r < 0
			elseif op == "<=" then r <= 0
			else r == 0
		if not ok then
			return false
		end
	end
	return true
end

return version
