--!strict
-- Tests the uploads of repkgs with fakes for gh and nix
local cli = require "../../tools/cli"
local lists = require "../../builder/lists"
local strings = require "../../builder/strings"
local types = require "../../builder/types"

type Build = types.Build
type Path = types.Path
type Run = { code: number, err: string, calls: string, sources: any }

-- `gh release view` prints $ASSETS, or fails when that is empty
local FAKES: { [string]: string } = {
	gh = [[
echo "gh $*" >>"$TOP/calls"
[ "$2" = view ] || exit 0
[ -z "$ASSETS" ] || { echo "$ASSETS"; exit 0; }
echo "release not found" >&2
exit 1
]],
	nix = [[case $1 in config) echo x86_64-linux ;; *) echo sha256-bundle ;; esac]],
	["nix-instantiate"] = [[echo '"1.2"']],
	["nix-build"] = [[
while [ $# -gt 0 ]; do [ "$1" = system ] && system=$2; shift; done
if [ -z "$system" ]; then echo /nix/store/bundle; exit; fi
out=$TOP/out-$system
mkdir -p "$out"
echo "nar $system" >"$out/seed-5-$system.nar.xz"
echo "sha256-new-$system" >"$out/nar-hash"
echo "$out"
]],
	["nix-store"] = [[echo nar]],
	xz = "cat",
	git = "echo c0ffee",
}

local SEED = [=[
[[source]]
key = "x86_64-linux"
url = "https://example.org/seed-{version}-x86_64-linux.nar.xz"
hash = "sha256-old"

[[source]]
key = "aarch64-linux"
url = "https://example.org/seed-{version}-aarch64-linux.nar.xz"
hash = "sha256-old"

[pin]
version = "@"
]=]

local function bootstrap_sources(key: string): string
	return `[[source]]\nkey = "{key}"\nurl = "https://example.org/tool-\{version}"\nhash = "sha256-up"\n\n[pin]\nversion = "1.1"\n`
end

-- Runs repkgs on a tree with only `file`
local function repkgs(b: Build, file: string, text: string, assets: string?, args: { string }): Run
	local top = b.cwd / "tree"
	top:remove()
	for _, dir in { "builder", "tools" } do
		(b.builder.parent / dir):copy(top / dir)
	end
	for name, script in FAKES do
		local fake = top / "bin" / name
		fake:write(`#!/bin/sh\n{script}\n`)
		fake:make_executable()
	end
	local sources = top / file
	sources:write(text);
	(top / "calls"):write ""
	local r = b.try {
		{ "luau-host", top / "tools/repkgs/main.luau" } :: { any },
		args,
		env = {
			PATH = `{top}/bin:{b.env.PATH}`,
			TOP = top,
			TMPDIR = top,
			HOME = top,
			ASSETS = assets or "",
		},
	}
	return {
		code = r.code,
		err = r.err,
		calls = (top / "calls"):read(),
		sources = b.toml.read(sources),
	}
end

local function ok(what: string, r: Run, holds: boolean)
	if not holds then
		error(`FAIL: {what}\nexit code {r.code}\n{r.err}\n{r.calls}`, 0)
	end
end

-- Stops with `message`, before anything is uploaded or written
local function refuses(b: Build, what: string, message: string, r: Run, text: string)
	ok(what, r, r.code == 1 and strings.has(r.err, message))
	ok(`{what}: nothing uploaded`, r, not strings.has(r.calls, "upload") and not strings.has(r.calls, "create"))
	ok(`{what}: file unchanged`, r, b.json.encode(r.sources) == b.json.encode(b.toml.decode(text)))
end

local function source(r: Run, key: string): any
	return lists.filter(r.sources.source, function(s: any): boolean
		return s.key == key
	end)[1]
end

local function bootstraps(b: Build)
	local file, args = "pkgs/to/tool-bootstrap/sources.toml", { "bootstrap", "tool" }
	local r = repkgs(b, file, bootstrap_sources "x86_64-linux", nil, args)
	local new = source(r, "riscv64-linux")
	ok("the key is the one that packages look for", r, r.code == 0 and new ~= nil)
	local url = "https://github.com/Mic92/repkgs/releases/download/bootstrap-tool-1.2/tool-1.2-riscv64-linux.nar.xz"
	ok("the url names the version that was uploaded, not the pin", r, new.url == url)
	ok("uptrack leaves it alone", r, new.frozen ~= nil)

	for _, key in { "linux-x86_64", "rustc-x86_64", "default" } do
		local text = bootstrap_sources(key)
		refuses(b, `keys like {key}`, "cannot use a bundle", repkgs(b, file, text, nil, args), text)
	end
end

local function seeds(b: Build)
	local file = "pkgs/se/seed/sources.toml"
	local function seed(pin: string, assets: string?, systems: string): (Run, string)
		local text = strings.replace(SEED, "@", pin)
		return repkgs(b, file, text, assets, { "seed", "--systems", systems }), text
	end
	-- The release has the seed for x86_64, with this content
	local function release(content: string): string
		return `\{"assets":[\{"name":"seed-5-x86_64-linux.nar.xz","digest":"sha256:{b.hash(content)}"}]}`
	end

	local r = seed("4", nil, "x86_64-linux,aarch64-linux")
	ok("a new version", r, r.code == 0 and strings.has(r.calls, "release create seed-5"))
	ok("pins it", r, r.sources.pin.version == "5" and source(r, "aarch64-linux").hash == "sha256-new-aarch64-linux")

	local text
	r, text = seed("4", nil, "x86_64-linux")
	refuses(b, "a new version without aarch64-linux", "aarch64-linux", r, text)

	r = seed("5", nil, "x86_64-linux")
	ok("the same version for one system", r, r.code == 0 and source(r, "aarch64-linux").hash == "sha256-old")

	r, text = seed("5", release "something else\n", "x86_64-linux")
	refuses(b, "a release with other content", "build.nix", r, text)

	r = seed("5", release "nar x86_64-linux\n", "x86_64-linux,aarch64-linux")
	ok("adds a system to a release", r, r.code == 0 and strings.has(r.calls, "seed-5-aarch64-linux.nar.xz"))
	ok("leaves equal files alone", r, not strings.has(r.calls, "seed-5-x86_64-linux.nar.xz"))
end

return function(raw: any)
	local b = cli.host(raw)
	bootstraps(b)
	seeds(b)
	b.path(b.env.out):mkdir()
end
