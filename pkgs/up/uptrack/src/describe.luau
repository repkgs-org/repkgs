--!strict
-- Writes the pull request title and text (README.md, "Pull requests") for updates since a base revision. The
-- author still has to fill in the risk and the findings from the changelog
local cli = require "../../../../tools/cli"
local lists = require "../../../../builder/lists"
local nix = require "./nix"
local pipeline = require "./pipeline"
local purl = require "./purl"
local strings = require "../../../../builder/strings"
local types = require "../../../../builder/types"

local insert = table.insert

type Build = types.Build
type Package = pipeline.Package
-- `old` is the [pin] at the base revision
export type Changed = { package: Package, old: any }
type Patch = { file: string, state: "applies" | "upstream" | "fails" | "unknown" }

local describe = {}

function describe.changed(b: Build, packages: { Package }, base: string): { Changed }
	local root = nix.root(b)
	local out: { Changed } = {}
	for _, package in packages do
		local r = b.try { "git -C ? show ?:?", root, base, package.file:from(root) }
		local old = if r.code == 0 then b.toml.decode(r.out).pin or {} else {}
		if old.version ~= package.pin.version then
			insert(out, { package = package, old = old })
		end
	end
	return out
end

local function derivations(b: Build, dir: types.Path): { string }
	local file = dir / "nix/checks.nix"
	return lists.unique(strings.words(nix.output(b, `nix-instantiate {file}`, { "nix-instantiate", file })))
end

-- Counts the derivations of nix/checks.nix that differ from `base`
function describe.rebuilds(b: Build, base: string): { changed: number, total: number }
	local root = nix.root(b)
	local old = cli.with_temp_dir(b, function(dir): { string }
		local tree = dir / "tree"
		local add = { "git -C ? worktree add --detach --quiet ? ?", root, tree, base } :: types.Program
		nix.output(b, `git worktree add {base}`, add)
		local ok, found = pcall(derivations, b, tree)
		-- A leftover worktree is only worth a log line, the count is still valid
		local removed = b.try { "git -C ? worktree remove --force ?", root, tree }
		if removed.code ~= 0 then
			b.log("git worktree remove", removed.err)
		end
		return if ok then found else error(found, 0)
	end)
	local before: { [string]: boolean } = {}
	for _, d in old do
		before[d] = true
	end
	local new = derivations(b, root)
	local changed = lists.filter(new, function(d)
		return not before[d]
	end)
	return { changed = #changed, total = #new }
end

-- Tries the patches beside sources.toml on the new source, with the same flags as the builder. "upstream" means
-- a patch only applies in reverse. "unknown" means that there is no source to try, because it did not build or
-- because only the bootstrap uses the package (glibc)
local function patches(b: Build, package: Package): { Patch }
	local files = package.dir:glob "*.patch"
	if #files == 0 then
		return {}
	end
	local ok, src = pcall(nix.build, b, `{package.name}.src`)
	local function fits(patch: types.Path, flags: { string }): boolean
		return b.try({ "patch -p1 -F0 --dry-run -s -f ? -d ? -i ?", flags, src, patch }).code == 0
	end
	return lists.map(files, function(f: types.Path): Patch
		return {
			file = f.name,
			state = if not ok
				then "unknown"
				elseif fits(f, {}) then "applies"
				elseif fits(f, { "-R" }) then "upstream"
				else "fails",
		}
	end)
end

local function links(c: Changed): { string }
	local u, pin = purl.parse(c.package.upstream.purl :: string), c.package.pin
	local v = pin.version
	if u.type == "github" then
		local repo = `https://github.com/{u.namespace}/{u.name}`
		if not pin.tag then
			return { `{repo}/releases` }
		end
		local release = `{repo}/releases/tag/{pin.tag}`
		return if c.old.tag then { release, `{repo}/compare/{c.old.tag}...{pin.tag}` } else { release }
	elseif u.type == "pypi" then
		return { `https://pypi.org/project/{u.name}/{v}/` }
	elseif u.type == "cargo" then
		return { `https://crates.io/crates/{u.name}/{v}` }
	elseif u.type == "npm" then
		local name = if u.namespace == "" then u.name else `{u.namespace}/{u.name}`
		return { `https://www.npmjs.com/package/{name}/v/{v}` }
	elseif u.type == "hackage" then
		return { `https://hackage.haskell.org/package/{u.name}-{v}/changelog` }
	elseif u.type == "gnu" then
		return { `https://ftp.gnu.org/gnu/{u.name}/` }
	end
	local url = c.package.watch.url or u.qualifiers.url
	return if url then { url } else {}
end

local function what(c: Changed): string
	local to = c.package.pin.version
	return if c.old.version then `{c.old.version} -> {to}` else `new package at {to}`
end

local function patch_lines(of: string, name: string, tried: { Patch }): { string }
	local fitting = lists.filter(tried, function(p)
		return p.state == "applies"
	end)
	local out: { string } = {}
	if #fitting > 0 then
		insert(out, `- [x] {of}{#fitting} local patch(es) apply to the new source (\`patch --dry-run\`)`)
	end
	local SAYS = {
		upstream = "applies only in reverse: upstream contains it, remove it",
		fails = "does not apply to the new source",
		unknown = `not tried: \`nix-build -A {name}.src\` gives no source`,
	}
	for _, p in tried do
		if p.state ~= "applies" then
			insert(out, `- [ ] {of}\`{p.file}\` {(SAYS :: any)[p.state]}`)
		end
	end
	return out
end

-- One package uses the update form, several use the batch form named `group`. `count` is nil when rebuilds were
-- not counted
function describe.render(
	b: Build,
	changed: { Changed },
	count: { changed: number, total: number }?,
	group: string
): { title: string, body: string }
	local one = #changed == 1
	local first = changed[1]
	local lines: { string } = {}
	local function add(...: string)
		lines = lists.concat(lines, { ... })
	end
	if one then
		local date = if first.package.pin.date then `, released {first.package.pin.date}` else ""
		add(`\`uptrack apply {first.package.name}\`: {what(first)}{date}.`)
	else
		add(`{#changed} updates from \`uptrack apply\`, one commit for each package.`, "")
		add("| Package | From | To | Released |", "| --- | --- | --- | --- |")
		for _, c in changed do
			local pin = c.package.pin
			add(`| \`{c.package.name}\` | {c.old.version or "-"} | {pin.version} | {pin.date or ""} |`)
		end
	end
	local rebuilds = if count then `{count.changed} of {count.total} (\`nix/checks.nix\`)` else "not counted"
	add("", "## Impact", "", `- Rebuilds: {rebuilds}`, "- Platforms: no change")
	add("- Risk: low | medium | high, with one reason", "", "## Tested", "")
	for _, c in changed do
		add(
			table.unpack(
				patch_lines(if one then "" else `\`{c.package.name}\`: `, c.package.name, patches(b, c.package))
			)
		)
	end
	add("- [ ] built alone on this base: CI does that", "- [ ] upstream changelog read", "", "## Notes", "")
	for _, c in changed do
		add(`- {if one then "Upstream" else `\`{c.package.name}\``}: {table.concat(links(c), ", ")}`)
	end
	return {
		title = if one then `{first.package.name}: {what(first)}` else `updates: {group}, {#changed} packages`,
		body = table.concat(lines, "\n"),
	}
end

return describe
