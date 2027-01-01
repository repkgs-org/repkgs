--!strict
-- The subset of PEP 508 environment markers that uv writes into uv.lock: variables such as sys_platform,
-- compared with == != < <= > >= ~= in "not in" and combined with and, or, not and parentheses. fetch/uv.luau
-- supplies the variables
local lists = require "./lists"
local strings = require "./strings"

local pep508 = {}

local function tokenize(text: string): { string }
	local out: { string } = {}
	local at = 1
	while at <= #text do
		local token = text:match("^'[^']*'", at)
			or text:match("^not in%f[^%w_]", at)
			or text:match("^[%w_]+", at)
			or text:match("^===", at)
			or text:match("^[=!<>~]=", at)
			or text:match("^[<>()]", at)
		if token then
			table.insert(out, token)
		end
		at += if token then #token else 1
	end
	return out
end

-- "3.14.7" gives {3, 14, 7}. A non-numeric tail is ignored: "3.14.0rc1" gives {3, 14, 0}
local function release(version: string): { number }
	return lists.map(version:split ".", function(part: string): number
		return tonumber(part:match "^%d+" or "0") :: number
	end)
end

-- Compares the first `width` components and returns -1, 0 or 1. Missing ones count as 0
local function order(a: { number }, b: { number }, width: number): number
	for i = 1, width do
		local x, y = a[i] or 0, b[i] or 0
		if x ~= y then
			return if x < y then -1 else 1
		end
	end
	return 0
end

local OPERATORS = { "in", "not in", "==", "!=", "<", "<=", ">", ">=", "~=", "===" }

-- Values that do not look like versions can only be tested for equality or with `in`. Versions compare by PEP
-- 440 release segments
local function compare(lhs: string, op: string, rhs: string): boolean
	if op == "in" then
		return strings.has(rhs, lhs)
	elseif op == "not in" then
		return not strings.has(rhs, lhs)
	elseif not (lhs:match "^%d" and rhs:match "^%d") then
		return (op == "==" and lhs == rhs) or (op == "!=" and lhs ~= rhs)
	end
	-- PEP 440 prefix match, for example == 3.14.*
	local prefix = rhs:match "^(.*)%.%*$"
	if prefix and (op == "==" or op == "!=") then
		local want = release(prefix)
		local have = release(lhs)
		return (#have >= #want and order(have, want, #want) == 0) == (op == "==")
	end
	local a, b = release(lhs), release(rhs)
	local o = order(a, b, math.max(#a, #b))
	if op == "~=" then
		return o >= 0 and #a >= #b - 1 and order(a, b, #b - 1) == 0
	end
	return (op == "==" and o == 0)
		or (op == "!=" and o ~= 0)
		or (op == "<" and o < 0)
		or (op == "<=" and o <= 0)
		or (op == ">" and o > 0)
		or (op == ">=" and o >= 0)
end

function pep508.evaluate(marker: string, vars: { [string]: string }): boolean
	local tokens, at = tokenize(marker), 1
	local function take(): string
		local token = tokens[at]
		assert(token, `pep508: cannot parse \`{marker}\``)
		at += 1
		return token
	end
	local function operand(token: string): string
		local literal = token:match "^'(.*)'$"
		local value = literal or vars[token]
		-- Treating an unknown variable as empty would give wrong answers silently
		assert(value, `pep508: unknown marker variable {token} in \`{marker}\``)
		return value
	end
	-- Recursive descent: `or` binds weaker than `and`
	local either: () -> boolean
	local function atom(): boolean -- ( expr ) | not atom | 'lhs' op 'rhs'
		local token = take()
		if token == "(" then
			local value = either()
			assert(take() == ")", `pep508: cannot parse \`{marker}\``)
			return value
		elseif token == "not" then
			return not atom()
		end
		local op, rhs = take(), take()
		assert(table.find(OPERATORS, op), `pep508: cannot parse \`{marker}\``)
		return compare(operand(token), op, operand(rhs))
	end
	local function both(): boolean
		local value = atom()
		while tokens[at] == "and" do
			at += 1
			value = atom() and value
		end
		return value
	end
	function either(): boolean
		local value = both()
		while tokens[at] == "or" do
			at += 1
			value = both() or value
		end
		return value
	end
	local value = either()
	assert(at > #tokens, `pep508: cannot parse \`{marker}\``)
	return value
end

return pep508
