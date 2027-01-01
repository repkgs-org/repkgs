--!strict
-- Uploads store paths built on this machine as nar.xz to a GitHub release, and writes URL and hash into the
-- sources.toml of the package that uses them
local cli = require "../cli"
local strings = require "../../builder/strings"
local lists = require "../../builder/lists"
local nix = require "./nix"
local types = require "../../builder/types"

type Build = types.Build
type Path = types.Path
type Built = { key: string, file: Path, hash: string }

local REPO = "Mic92/repkgs"

local function key_of(x: { key: string }): string
	return x.key
end

-- Never replaces a published file, because that would break every checkout that pins its hash. `advice` is for
-- the error
local function release(b: Build, repo: string, tag: string, notes: string, files: { Path }, advice: string)
	local published: { [string]: string } = {}
	local r = b.try { "gh release view ? -R ? --json assets", tag, repo }
	if r.code == 0 then
		for _, asset in b.json.decode(r.out).assets do
			published[asset.name] = asset.digest or "no digest"
		end
	elseif not strings.has(r.err, "release not found") then
		error(`gh release view {tag}: {r.err}`, 0)
	end
	local new = lists.filter(files, function(f: Path)
		local digest = published[f.name]
		if digest and digest ~= `sha256:{f:hash()}` then
			error(`release {tag} of {repo} already has another {f.name}. {advice}`, 0)
		end
		return digest == nil
	end)
	if r.code ~= 0 then
		b.run { "gh release create ? -R ? --title ? --notes ?", tag, repo, tag, notes }
	end
	if #new > 0 then
		b.run { "gh release upload ? -R ? ?", tag, repo, new }
	end
end

-- All systems share one [pin], so a new version needs a file for each of them
local function check_systems(b: Build, file: Path, built: { Built }, version: string)
	local toml = b.toml.read(file)
	local missing = lists.without(lists.map(toml.source, key_of), lists.map(built, key_of))
	if toml.pin.version ~= version and #missing > 0 then
		error(`seed {version} needs all systems, add {table.concat(missing, ",")} to --systems`, 0)
	end
end

-- Replaces the [[source]] entries with the keys of `sources` and leaves the others as they are. `version`
-- becomes the new pin, which also changes the {version} in the URLs of the entries that stay
local function write_sources(b: Build, file: Path, sources: { any }, version: string?)
	local toml = b.toml.read(file)
	local kept = lists.filter(toml.source, function(s)
		return not lists.any(sources, function(new)
			return new.key == s.key
		end)
	end)
	local changes: { { any } } =
		{ { "source", if version then lists.concat(sources, kept) else lists.concat(kept, sources) } }
	if version then
		table.insert(changes, { "pin", b.json.object { { "version", version } } })
	end
	file:write(b.toml.encode(b.json.object(lists.concat(b.json.pairs(toml), changes))))
end

local function keys(built: { Built }): string
	return table.concat(lists.map(built, key_of), ", ")
end

local function files(built: { Built }): { Path }
	return lists.map(built, function(e)
		return e.file
	end)
end

local upload = {}

upload.seed = {
	usage = "[--systems A,B] [--repo OWNER/REPO]",
	doc = "build the seed nars on this machine (pkgs/se/seed/build.nix cross compiles), upload them as release "
		.. "seed-<version> and rewrite pkgs/se/seed/sources.toml. A new version needs all systems",
	options = { systems = "value", repo = "value" },
	run = function(b: Build, args: cli.Args)
		local here = nix.root(b) / "pkgs/se/seed"
		local repo: string = args.repo or REPO
		local build_system = b.output "nix config show system"
		local versions: { string } = {}
		local built = lists.map(
			string.split(args.systems or "x86_64-linux,aarch64-linux,riscv64-linux", ","),
			function(system: string): Built
				b.log("", `building seed nar for {system}`)
				local which = { "--argstr", "system", system, "--argstr", "buildSystem", build_system }
				local out = b.path(b.output { "nix-build ? -A nar ? --no-out-link", here / "build.nix", which })
				local file = assert(out:glob("*.nar.xz")[1], `{out} has no .nar.xz`)
				-- build.nix names the file seed-<version>-<system>
				local version = assert(file.name:match "^seed%-([^-]+)%-", `no version in {file.name}`)
				table.insert(versions, version)
				return { key = system, file = file, hash = strings.trim((out / "nar-hash"):read()) }
			end
		)
		versions = lists.unique(versions)
		if #versions ~= 1 then
			error(`systems disagree on seed version: {table.concat(versions, " ")}`, 0)
		end
		check_systems(b, here / "sources.toml", built, versions[1])
		local tag = `seed-{versions[1]}`
		local notes = `pkgs bootstrap seed {versions[1]}, built by pkgs/se/seed/build.nix`
		release(b, repo, tag, notes, files(built), "Raise the number in pkgs/se/seed/build.nix")

		local base = `https://github.com/{repo}/releases/download/seed-\{version}/seed-\{version}`
		local sources = lists.map(built, function(e): any
			return b.json.object({
				{ "key", e.key },
				{ "url", `{base}-{e.key}.nar.xz` },
				{ "hash", e.hash },
				{ "unpack", true },
				{ "name", "seed" },
			} :: { { any } })
		end)
		write_sources(b, here / "sources.toml", sources, versions[1])
		b.log("", `{tag}: uploaded {keys(built)}, wrote {here}/sources.toml`)
	end,
}

-- The output with its foreign libraries copied in and no store references (builder/bundle.luau), to be unpacked
-- by a `prebuilt = true` package
local BUNDLE = [[
{ root, name, platform }: with import (root + "/nix/set.nix") { inherit platform; }; bundle pkgs.${name}
]]

local function bootstrap(b: Build, name: string, cpus: { string }, repo: string, store_path: string?)
	local root = nix.root(b)
	local toml = assert(root:glob(`pkgs/*/{name}-bootstrap/sources.toml`)[1], `no package {name}-bootstrap`)
	-- nix/package.nix looks for <cpu>-linux when a package has one tarball per platform
	local found = lists.map(b.toml.read(toml).source, key_of)
	if #lists.filter(found, function(key): boolean
		return strings.ends(key, "-linux")
	end) == 0 then
		error(
			`{name}-bootstrap cannot use a bundle: it has the sources {table.concat(found, ", ")}, not <cpu>-linux`,
			0
		)
	end
	local version: string = nix.eval(b, "(package attr).version", nil, { attr = name })
	local tag = `bootstrap-{name}-{version}`
	local built = lists.map(cpus, function(cpu): Built
		b.log("", `building {name} {version} for {cpu}`)
		local which = { "--arg", "root", root, "--argstr", "name", name, "--argstr", "platform", `{cpu}-linux` }
		local out = store_path or b.output { "nix-build", nix.FEATURES, "-E", BUNDLE, which, "--no-out-link" }
		local file = b.path(b.env.TMPDIR or "/tmp") / `{name}-{version}-{cpu}-linux.nar.xz`
		b.run { "nix-store --dump ? | xz -T0 -9e", out, stdout = file }
		local hash = b.output { "nix-store -q --hash ?", out }
		return {
			key = `{cpu}-linux`,
			file = file,
			hash = b.output { "nix hash convert --hash-algo sha256 --to sri ?", hash },
		}
	end)
	local commit = b.output { "git -C ? rev-parse --short HEAD", root }
	local notes = `{name} {version} cross built by repkgs commit {commit}, for cpus upstream has no binaries for`
	local advice = "If no commit pins it, delete it with `gh release delete-asset`"
	release(b, repo, tag, notes, files(built), advice)

	-- The pin of <name>-bootstrap can be another version, and updating it uploads nothing
	local base = `https://github.com/{repo}/releases/download/{tag}/{name}-{version}`
	local sources = lists.map(built, function(e): any
		return b.json.object({
			{ "key", e.key },
			{ "url", `{base}-{e.key}.nar.xz` },
			{ "hash", e.hash },
			{ "name", name },
			{ "frozen", `{version}, cross built by repkgs bootstrap` },
		} :: { { any } })
	end)
	write_sources(b, toml, sources)
	b.log("", `{tag}: uploaded {keys(built)}, wrote {toml}`)
end

upload.bootstrap = {
	usage = "[--cpus A,B] [--repo OWNER/REPO] [--store-path PATH] PACKAGE…",
	doc = "for cpus upstream has no binaries for (default riscv64): cross build a package, upload it as release "
		.. "bootstrap-<pkg>-<version> and add it to pkgs/*/<pkg>-bootstrap/sources.toml, which then fetches it like an "
		.. "upstream tarball. --store-path: already built (on another machine, `nix copy`ed here)",
	options = { cpus = "value", repo = "value", ["store-path"] = "value" },
	run = function(b: Build, args: cli.Args)
		local cpus = string.split(args.cpus or "riscv64", ",")
		if #args.rest == 0 then
			error("repkgs bootstrap <package>…", 0)
		elseif args.store_path and #cpus * #args.rest > 1 then
			error("--store-path is one package for one cpu", 0)
		end
		for _, name in args.rest do
			bootstrap(b, name, cpus, args.repo or REPO, args.store_path)
		end
	end,
}

return upload :: { [string]: cli.Command }
