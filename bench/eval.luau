#!/usr/bin/env luau-host
--!strict
-- Compares the evaluation cost of repkgs and the pinned nixpkgs, for packages that both have (bench/eval.nix).
-- Runs nix-instantiate several times and keeps the fastest run, with counters from NIX_SHOW_STATS and peak RSS
-- from GNU time. `case` is "set" for all shared packages, pkg:<name>, or first:<n> for a random prefix
local strings = require "../builder/strings"
local cli = require "../tools/cli"
local lists = require "../builder/lists"
local nix = require "../tools/repkgs/nix"
local types = require "../builder/types"

local w = strings.words

local insert = table.insert

type Build = types.Build
type Side = "ours" | "theirs"
type Row = { [string]: any }

local FIELDS = w "case side wall_s cpu_s rss_MB thunks attrs calls"

local function round(x: number): number
	return tonumber(string.format("%.2f", x)) :: number
end

local function measure(b: Build, stats: types.Path, case: string, side: Side, names: { string }, rounds: number): Row
	local file = b.builder.parent / "bench/eval.nix"
	local expr = "{ file, side, names }: (import file).${side} names"
	local arguments = { "--arg", "file", file, "--argstr", "side", side, "--argstr", "names", b.json.encode(names) }
	local best: { wall: number, rss: number, stats: any }? = nil
	for _ = 1, rounds do
		local r: types.Result
		local wall = cli.elapsed(function()
			r = b.try {
				"time -f %M nix-instantiate ? -E ? ?",
				nix.FEATURES,
				expr,
				arguments,
				env = { NIX_SHOW_STATS = "1", NIX_SHOW_STATS_PATH = stats },
			}
		end)
		if r.code ~= 0 then
			error(r.err, 0)
		end
		if not best or wall < best.wall then
			-- GNU time prints its line last
			local rss = tonumber(r.err:match "(%d+)%s*$") :: number
			best = { wall = wall, rss = rss, stats = b.json.read(stats) }
		end
	end
	local result = assert(best, "no round")
	return {
		case = case,
		side = side,
		wall_s = round(result.wall),
		cpu_s = round(result.stats.cpuTime),
		rss_MB = result.rss // 1024,
		thunks = result.stats.nrThunks,
		attrs = result.stats.sets.elements,
		calls = result.stats.nrFunctionCalls,
	}
end

local function shuffled(names: { string }): { string }
	local out = table.clone(names)
	for i = #out, 2, -1 do
		local j = math.random(i)
		out[i], out[j] = out[j], out[i]
	end
	return out
end

local function run(b: Build, args: cli.Args)
	local rounds = tonumber(args.rounds or "3")
	if not rounds or rounds < 1 then
		error("--rounds wants a number", 0)
	end
	local file = b.builder.parent / "bench/eval.nix"
	local pairs_expr = { "--eval", "--json", "--strict", "-E", "{ file }: (import file).pairs", "--arg", "file", file }
	local shared = b.json.decode(b.output { "nix-instantiate", nix.FEATURES, "--read-write-mode", pairs_expr })
	local aliases: { string } = {}
	local ours = lists.map(shared, function(p): string
		if p.our ~= p.np then
			insert(aliases, `{p.our}={p.np}`)
		end
		return p.our
	end)
	print(`{#ours} packages on both sides, aliases: {table.concat(aliases, " ")}`)

	local order = shuffled(ours)
	local cases: { { name: string, names: { string } } } = { { name = "set", names = ours } }
	for _, name in string.split(args.each or "jq,zstd,curl,cmake,git,cpython314", ",") do
		insert(cases, { name = `pkg:{name}`, names = { name } })
	end
	for _, count in { 1, 5, 10, 25, 50, 100, #order } do
		insert(cases, { name = `first:{count}`, names = lists.slice(order, 1, count) })
	end
	local rows: { Row } = {}
	for _, case in cases do
		for _, side in { "ours", "theirs" } :: { Side } do
			b.log("", `  {case.name} {side}`)
			local row = cli.with_temp_dir(b, function(dir): Row
				return measure(b, dir / "stats", case.name, side, case.names, rounds)
			end)
			insert(rows, row)
		end
	end
	print(cli.table(rows, FIELDS))
	print "\nset, theirs / ours"
	for _, field in lists.slice(FIELDS, 3) do
		print(`{field}  {string.format("%.1f", rows[2][field] / rows[1][field])}`)
	end
	if args.save then
		local records = lists.map(rows, function(row): any
			return b.json.record(row, FIELDS)
		end);
		(b.cwd / args.save):write(b.json.encode(records, 2))
	end
end

return function(raw: any, args: { string })
	cli.command(raw, args, "bench/eval", {
		usage = "[--rounds N] [--each jq,git,…] [--save FILE]",
		doc = "times the evaluation of repkgs against the pinned nixpkgs. --each: packages that get a case of their own. "
			.. "--save: the rows as JSON, for eval-plot.py",
		options = { rounds = "value", each = "value", save = "value" },
		run = run,
	})
end
