--!strict
-- Parses a command line such as `make -j? | tee log`: words, quotes, `|` between programs, and `?` for a value
local paths = require "./paths"

type Stage = { string }

-- Shell syntax that people would expect to work
local SHELL = "[$`\\;&<>()*]"

return function(text: string, values: { any }): { Stage }
	local count, used = #values, 0
	local stages: { Stage } = { {} :: Stage }
	local word: string? = nil -- "" is a word too, from an empty quote or value
	local at = 1

	local function stop(message: string): never
		error(`{message} in the command: {text}`, 0)
	end
	local function scalar(value: any, n: number): string
		if type(value) ~= "string" and type(value) ~= "number" and not paths.is(value) then
			stop(`value {n} is a {type(value)}`)
		end
		return tostring(value)
	end
	local function finish()
		if word then
			table.insert(stages[#stages], word)
			word = nil
		end
	end

	while at <= #text do
		local c = text:sub(at, at)
		if c:find "%s" then
			finish()
		elseif c == "|" then
			finish()
			table.insert(stages, {} :: Stage)
		elseif c == "'" or c == '"' then
			local close = text:find(c, at + 1, true) or stop(`no closing {c}`)
			word = (word or "") .. text:sub(at + 1, close - 1)
			at = close
		elseif c == "?" then
			used += 1
			local value: any = values[used]
			if used > count then
				stop(`{count} values, but more ?`)
			elseif paths.is_list(value) then
				if word or not text:find("^[%s|]", at + 1) and at < #text then
					stop(`value {used} is a list, so its ? must be a word of its own`)
				end
				for _, item in value do
					table.insert(stages[#stages], scalar(item, used))
				end
			else
				word = (word or "") .. scalar(value, used)
			end
		elseif c:find(SHELL) then
			stop(`{c} is not special here, so quote it`)
		else
			word = (word or "") .. c
		end
		at += 1
	end
	finish()
	if used < count then
		stop(`{count} values, but {used} ?`)
	end
	for _, stage in stages do
		if #stage == 0 then
			stop "a program is missing"
		end
	end
	return stages
end
