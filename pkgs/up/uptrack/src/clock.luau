--!strict
-- Dates as seconds since 1970-01-01 UTC
local types = require "../../../../builder/types"

local clock = {}

local DAY = 86400

-- Algorithm: https://howardhinnant.github.io/date_algorithms.html
local function days(y: number, m: number, d: number): number
	y -= if m <= 2 then 1 else 0
	local era = y // 400
	local yoe = y - era * 400
	local doy = (153 * (m + (if m > 2 then -3 else 9)) + 2) // 5 + d - 1
	return era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
end

-- Accepts 2025-05-18, 2025-05-18T10:11:12.123Z and 2025-05-18T10:11:12+02:00
function clock.parse(text: string): number
	local y, m, d = text:match "^(%d%d%d%d)%-(%d%d)%-(%d%d)"
	assert(y and m and d, `no date: {text}`)
	local at = days(tonumber(y) :: number, tonumber(m) :: number, tonumber(d) :: number) * DAY
	local h, min, s, zone = text:match "^..........[T ](%d%d):(%d%d):(%d%d)[%d.]*(.*)$"
	if h and min and s and zone then
		at += (tonumber(h) :: number) * 3600 + (tonumber(min) :: number) * 60 + (tonumber(s) :: number)
		local sign, zh, zm = zone:match "^([+-])(%d%d):?(%d%d)$"
		if sign and zh and zm then
			local offset = (tonumber(zh) :: number) * 3600 + (tonumber(zm) :: number) * 60
			at -= if sign == "+" then offset else -offset
		end
	end
	return at
end

-- Returns a date like 2025-05-18
function clock.date(at: number): string
	local z = at // DAY + 719468
	local era = z // 146097
	local doe = z - era * 146097
	local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
	local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
	local mp = (5 * doy + 2) // 153
	local m = if mp < 10 then mp + 3 else mp - 9
	local y = yoe + era * 400 + (if m <= 2 then 1 else 0)
	return string.format("%04d-%02d-%02d", y, m, doy - (153 * mp + 2) // 5 + 1)
end

-- "10min", "6hr", "30d", "2wk" -> seconds
local UNITS: { [string]: number } = { sec = 1, s = 1, min = 60, hr = 3600, h = 3600, day = DAY, d = DAY, wk = 7 * DAY }
function clock.duration(text: string): number
	local count, unit = text:match "^%s*([%d.]+)%s*(%a+)%s*$"
	local seconds = UNITS[unit or ""]
	assert(count and seconds, `no duration: {text}. Known units: sec min hr day d wk`)
	return (tonumber(count) :: number) * seconds
end

local now: number? = nil
-- Cached, since a run is short compared to the ages measured with it
function clock.now(b: types.Build): number
	local at = now or tonumber(b.output { "date", "+%s" }) :: number
	now = at
	return at
end

return clock
