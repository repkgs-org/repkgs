--!strict
-- Solves the Haskell packages of locks/hackage.toml, the one version set that all cabal packages share, with
-- `cabal freeze`. The current set is passed as preferences, so that packages agree on versions where possible.
-- When an entry still changes it is logged, and the other Haskell packages should be built again
local cli = require "../../../../tools/cli"
local http = require "./http"
local nix = require "./nix"
local strings = require "../../../../builder/strings"
local types = require "../../../../builder/types"

local w = strings.words
local insert = table.insert

type Build = types.Build
-- `src` is the sha256 of the tarball, which has to be downloaded because Hackage publishes none. `rev` and
-- `cabal` are the newest revision of the .cabal file and its sha256
export type Entry = { version: string, src: string, rev: string, cabal: string }
-- Options under `cabal` in package.nix
export type Options = { project: string?, flags: { string }? }

local HACKAGE = "https://hackage.haskell.org/package"

-- Returns what cabal's solver picks for the project in `src`/`sub`, preferring `old`. Copies the whole source,
-- to `top`, because cabal.project can refer to sibling directories
local function solve(
	b: Build,
	top: types.Path,
	src: types.Path,
	sub: string,
	o: Options,
	old: { [string]: Entry }
): { { name: string, version: string } }
	local ghc = `{nix.build(b, "ghc-bootstrap")}/bin/ghc`
	local cabal = `{nix.build(b, "cabal-bootstrap")}/bin/cabal`
	local home = b.path(b.env.XDG_CACHE_HOME or `{b.env.HOME}/.cache`) / "uptrack/cabal"
	src:real():copy(top)
	local work = top / sub
	local project = work / "cabal.project"
	local preferences: { string } = {}
	for name, e in old do
		insert(preferences, `{name} =={e.version}`)
	end
	table.sort(preferences)
	local base = if project:exists() then project:read() else "packages: ."
	project:write(`{base}\n{o.project or ""}\npreferences: {table.concat(preferences, ", ")}\n`)

	local env = { CABAL_DIR = home }
	if #home:glob "packages/*/01-index.tar" == 0 then
		nix.output(b, "cabal update", { cabal, "update", env = env })
	end
	local off = w "--disable-tests --disable-benchmarks"
	local freeze = { cabal, "freeze", `--project-dir={work}`, "-w", ghc, off, o.flags or {}, env = env }
	nix.output(b, "cabal freeze", freeze :: any, 8)
	local out, seen = {}, {} :: { [string]: boolean }
	for name, version in string.gmatch((work / "cabal.project.freeze"):read(), "any%.([%w%-]+) ==([%d.]+)") do
		if name and version and not seen[name] then
			seen[name] = true
			insert(out, { name = name, version = version })
		end
	end
	return out
end

local lock_hackage = {}

-- The newest entry of a package's /revisions/ page, or nil when Hackage does not have the package
function lock_hackage.newest_revision(b: Build, url: string): { number: number, sha256: string }?
	local r = http.get(b, url)
	if r.status == 404 then
		return nil
	elseif r.status ~= 200 then
		error(`GET {url} → {r.status}`, 0)
	end
	local all = b.json.decode(r.body)
	return all[#all]
end

function lock_hackage.lock(
	b: Build,
	src: types.Path,
	sub: string,
	o: Options,
	old: { [string]: Entry }
): { [string]: Entry }
	local out: { [string]: Entry } = {}
	local moved: { { name: string, version: string } } = {}
	local solved = cli.with_temp_dir(b, function(top): { { name: string, version: string } }
		return solve(b, top, src, sub, o, old)
	end)
	for _, p in solved do
		local known = old[p.name]
		if known and known.version == p.version then
			out[p.name] = known
		else
			insert(moved, p)
		end
	end
	local revisions = http.batch(b, moved, function(p)
		return lock_hackage.newest_revision(b, `{HACKAGE}/{p.name}-{p.version}/revisions/`)
	end)
	local urls: { string }, hex = {}, {} :: { string }
	local found: { { name: string, version: string, rev: number } } = {}
	for i, p in moved do
		if not revisions[i].ok then
			error(revisions[i].value, 0)
		end
		local last, id = revisions[i].value, `{p.name}-{p.version}`
		if not last then
			-- `cabal freeze` also lists GHC's boot packages, some of which are not on Hackage
			b.log("", `  {id} skipped, Hackage does not have it`)
			continue
		end
		local was = if old[p.name] then ` (was {old[p.name].version})` else ""
		b.log("", `  {id} r{last.number}{was}`)
		insert(urls, `{HACKAGE}/{id}/{id}.tar.gz`)
		insert(hex, last.sha256)
		insert(found, { name = p.name, version = p.version, rev = last.number })
	end
	local tarballs, cabals = nix.prefetch(b, urls), nix.sri(b, hex)
	for i, f in found do
		out[f.name] = { version = f.version, src = tarballs[i], rev = tostring(f.rev), cabal = cabals[i] }
	end
	return out
end

return lock_hackage
