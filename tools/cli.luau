--!strict
-- The command line of the programs that people run: uptrack, repkgs and the ones in bench/. Unlike a build they
-- print plain text instead of Nix log messages, and a failure is one line without a trace
local lists = require "../builder/lists"
local host = require "../builder/host"
local strings = require "../builder/strings"
local types = require "../builder/types"

local insert = table.insert

type Build = types.Build

local cli = {}

local elapsed: (f: () -> ()) -> number

-- "value" takes the next argument
export type Options = { [string]: "flag" | "value" }
-- Options by name, with _ instead of -. `rest` has the other arguments in order
export type Args = { [string]: any, rest: { string } }
export type Program = {
	name: string,
	about: string,
	commands: { [string]: Command },
	order: { string }, -- of the commands in the help text
}
export type Command = {
	usage: string, -- without the command name
	doc: string,
	options: Options?,
	-- Passes all arguments on unparsed, for wrappers around another program
	raw: boolean?,
	run: (b: Build, args: Args) -> ...number, -- returns the exit code, default 0
}

local SHORT: { [string]: string } = { j = "json", n = "rounds", r = "remote" }

function cli.parse(arguments: { string }, options: Options): Args
	local out: Args = { rest = {} }
	local at = 1
	while at <= #arguments do
		local argument = arguments[at]
		at += 1
		local name, value = argument:match "^%-%-([%w%-]+)=(.*)$"
		name = name or argument:match "^%-%-([%w%-]+)$" or SHORT[argument:match "^%-(%a)$" or ""]
		if argument == "--" then
			out.rest = lists.concat(out.rest, lists.slice(arguments, at))
			break
		elseif not name then
			if strings.starts(argument, "-") and argument ~= "-" then
				error(`unknown option {argument}`, 0)
			end
			insert(out.rest, argument)
			continue
		end
		local kind = options[name]
		if not kind then
			error(`unknown option {argument}`, 0)
		elseif kind == "value" and not value then
			value = arguments[at]
			at += 1
			if not value then
				error(`{argument} wants a value`, 0)
			end
		end
		out[strings.gsub(name, "-", "_")] = if kind == "flag" then true else value
	end
	return out
end

-- Pads the cells so that each column has one width
function cli.align(rows: { { string } }): { { string } }
	local widths: { number } = {}
	for _, row in rows do
		for i, cell in row do
			widths[i] = math.max(widths[i] or 0, utf8.len(cell) or #cell)
		end
	end
	return lists.map(rows, function(row): { string }
		local cells: { string } = {}
		for i, cell in row do
			cells[i] = cell .. string.rep(" ", widths[i] - (utf8.len(cell) or #cell))
		end
		return cells
	end)
end

-- Shows these fields of the rows, below a header line
function cli.table(rows: { { [string]: any } }, fields: { string }): string
	local lines = { fields }
	for _, row in rows do
		insert(
			lines,
			lists.map(fields, function(f): string
				return tostring(if row[f] == nil then "" else row[f])
			end)
		)
	end
	local out = lists.map(cli.align(lines), function(cells): string
		return strings.gsub(table.concat(cells, "  "), "%s+$", "")
	end)
	return table.concat(out, "\n")
end

local function help(program: Program): string
	local lines = { program.about, "" }
	for _, name in program.order do
		local command = program.commands[name]
		insert(lines, `{program.name} {name} {command.usage}\n    {command.doc}`)
	end
	return table.concat(lines, "\n")
end

-- `b.builder` is the builder/ of the tree that contains the script
function cli.host(raw: any): Build
	local b: any = host(raw)
	local tree = b.path(raw.script).parent
	while not (tree / "builder/host.luau"):exists() do
		assert(tree.text ~= "/", `{raw.script} is in no tree with builder/`)
		tree = tree.parent
	end
	elapsed = raw.elapsed
	b.trace = false
	b.builder = tree / "builder"
	b.log = function(kind: string, text: string)
		raw.log(if kind == "" then text else `{kind}: {text}`)
	end
	return b
end

-- Seconds that `f` takes, by the monotonic clock. Phases have no access to it, so that builds cannot depend on
-- time
function cli.elapsed(f: () -> ()): number
	return elapsed(f)
end

-- Returns what `f` returns for a new temporary directory, which is removed also when `f` fails
function cli.with_temp_dir<R>(b: types.Host, f: (dir: types.Path) -> R): R
	local dir = b.path(b.output "mktemp -d -t repkgs.XXXXXX")
	local ok, result = pcall(f, dir)
	dir:remove()
	return if ok then result else error(result, 0)
end

-- Runs a program without subcommands, then exits
function cli.command(raw: any, arguments: { string }, name: string, command: Command)
	local b = cli.host(raw)
	if not command.raw and (table.find(arguments, "--help") or table.find(arguments, "-h")) then
		print(`{name} {command.usage}\n    {command.doc}`)
		return
	end
	local ok, result = pcall(function(): number?
		local given: Args = if command.raw then { rest = arguments } else cli.parse(arguments, command.options or {})
		local code: number? = command.run(b, given)
		return code
	end)
	if not ok then
		raw.log(`{name}: {result}`)
	end
	raw.exit(if ok then result or 0 else 1)
end

-- Runs the subcommand that the first argument names
function cli.main(raw: any, args: { string }, program: Program)
	local name = args[1] or "help"
	if name == "help" or name == "--help" or name == "-h" then
		print(help(program))
		return
	end
	local command = program.commands[name]
	if not command then
		raw.log(`{program.name}: no command {name}\n\n{help(program)}`)
		raw.exit(2)
		return
	end
	cli.command(raw, lists.slice(args, 2), `{program.name} {name}`, command)
end

return cli
