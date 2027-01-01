--!strict
-- Runs one producer: `luau-host main.luau PRODUCER BUILDER`, where BUILDER is the store path that contains
-- fetch/. Producers read their arguments from the environment, which holds the derivation's attributes
local dyn_drv = require "./dyn_drv"
local host = require "../host"
local types = require "../types"

type Producer = (b: types.Build, a: dyn_drv.Args) -> ()

-- The type checker only follows `require` with constant names
local PRODUCERS: { [string]: Producer } = {
	bun = require "./bun",
	cargo = require "./cargo",
	deno = require "./deno",
	deno_files = require "./deno_files",
	gems = require "./gems",
	go = require "./go",
	hackage = require "./hackage",
	hex = require "./hex",
	layout = require "./layout",
	luarocks = require "./luarocks",
	npm = require "./npm",
	pnpm = require "./pnpm",
	pypi = require "./pypi",
	pypi_vendor = require "./pypi_vendor",
	source = require "./source",
	winsdk = require "./winsdk",
	winsdk_assemble = require "./winsdk_assemble",
	yarn = require "./yarn",
}

return function(raw: any, args: { string })
	local b: types.Build = host(raw) :: any
	local produce = assert(PRODUCERS[args[1]], `no producer {args[1]}`)
	b.builder = b.path(args[2])
	-- Nix uses 0 for all cores, and b.njobs already defaults to that
	local cores = tonumber(b.env.NIX_BUILD_CORES) or 0
	if cores > 0 then
		b.njobs = cores
	end
	produce(b, b.env)
end
