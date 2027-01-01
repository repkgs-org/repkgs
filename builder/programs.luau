--!strict
-- Runs programs with the environment and directory that `b` has at the time of the call
local command = require "./command"
local lists = require "./lists"
local paths = require "./paths"
local types = require "./types"

type Program = types.Program

local OPTIONS = { "cwd", "env", "input", "stdout" }

-- Returns the array part and fails on nil in the middle, which is usually a missing argument. A nil at the end
-- is not visible here, only to the type checker
local function items(list: any, name: string): { any }
	local last = 0
	for k in list do
		if type(k) == "number" then
			last = math.max(last, k)
		end
	end
	for i = 1, last do
		if list[i] == nil then
			error(`nil at position {i} of {name}`, 0)
		end
	end
	return table.move(list, 1, last, 1, {})
end

local function check_options(program: any)
	for k in program do
		if type(k) == "string" and not table.find(OPTIONS, k) then
			error(`a program has no {k}`, 0)
		end
	end
end

local function argv(program: Program): { string }
	check_options(program)
	local out: { string } = {}
	local function add(arg: any)
		if type(arg) ~= "string" and type(arg) ~= "number" and not paths.is(arg) then
			error(`an argument after "{table.concat(out, " ")}" is a {type(arg)}`, 0)
		end
		table.insert(out, tostring(arg))
	end
	local first: any = program[1]
	if paths.is_list(first) then
		first = first[1]
	end
	local name = tostring(first or "a program")
	for _, arg in items(program, name) do
		if paths.is_list(arg) then
			for _, a in items(arg, `a list in {name}`) do
				add(a)
			end
		else
			add(arg)
		end
	end
	return out
end

-- Command lines become lists of words, with a program for each `|`
local function parsed(programs: { string | Program }): { Program }
	local out: { any } = {}
	for _, given in programs do
		local program: any = if type(given) == "string" then { given } else given
		local text: any = program[1]
		if type(text) ~= "string" or not string.find(text, "%s") then
			table.insert(out, program)
			continue
		end
		check_options(program)
		local first = #out + 1
		local values = lists.map(lists.slice(items(program, text), 2), function(value: any): any
			return if paths.is_list(value) then items(value, `a list in {text}`) else value
		end)
		for _, stage in command(text, values) do
			table.insert(out, stage)
		end
		for _, k in OPTIONS do
			out[first][k] = program[k]
		end
	end
	return out
end

return function(raw: any, b: types.Host)
	-- Converts a pipe to the arguments of the C++ functions. Options come from the first program
	local function pipe(...: string | Program): (any, any, any, any, any, any)
		local stages = parsed { ... }
		local first = stages[1]
		for i = 2, #stages do
			for _, k in OPTIONS do
				if (stages[i] :: any)[k] ~= nil then
					error(`{k} on program {i} of a pipe: it belongs on the first`, 0)
				end
			end
		end
		local env = table.clone(b.env)
		for k, v in first.env or {} do
			env[k] = if paths.is(v) then tostring(v) else v :: any
		end
		local cwd = (first.cwd or b.cwd).text
		env.PWD = cwd
		local stdout = first.stdout
		return lists.map(stages, argv), cwd, env, first.input, stdout and stdout.text, b.trace
	end

	function b.run(...: string | Program)
		raw.run(pipe(...))
	end
	function b.output(...: string | Program): string
		return raw.output(pipe(...))
	end
	function b.try(...: string | Program): types.Result
		return raw.try_run(pipe(...))
	end
	function b.exec(program: string | Program): never
		local stages, cwd, env, input, stdout = pipe(program)
		if #stages > 1 or input or stdout then
			error("exec: takes one program, without input and stdout", 0)
		end
		return raw.exec(stages[1], env, cwd)
	end
	function b.par<T, R>(list: { T }, f: (T) -> ...R, jobs: number?): { R }
		local cwd, env = b.cwd, table.clone(b.env)
		local results = raw.par(list, f, jobs or b.njobs)
		local same = b.cwd == cwd
		for _, pair in { { env, b.env }, { b.env, env } } do
			for k, v in pair[1] do
				same = same and pair[2][k] == v
			end
		end
		if not same then
			error("par: the calls share b.cwd and b.env, so give cwd and env to the program instead", 0)
		end
		return results
	end
	b.sleep = raw.sleep
	function b.which(name: string): types.Path?
		local found = raw.which(name, b.env.PATH or "", b.cwd.text)
		return if found then b.path(found) else nil
	end
	function b.tool(name: string): types.Path
		local found = b.which(name)
		return assert(found, `{name} not on PATH`)
	end
end
