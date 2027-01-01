--!strict
-- How builder/fetch/ reads lock files, without network and jig. An entry that has no usable hash must stop the
-- build, not disappear
local check = require "@builder/check"
local crates = require "@builder/fetch/crates"
local strings = require "@builder/strings"
local lists = require "@builder/lists"
local locks = require "@builder/fetch/locks"
local npm_registry = require "@builder/fetch/npm_registry"
local pep508 = require "@builder/pep508"
local types = require "@builder/types"
local urls = require "@builder/fetch/urls"
local uv = require "@builder/fetch/uv"

type Build = types.Build
type Check = check.Check

local SHA = string.rep("ab", 32)

-- Returns "<value of a> <value of b>" for each row
local function shown(rows: { any }, ...: string): { string }
	local fields = { ... }
	return lists.map(rows, function(row): string
		return table.concat(
			lists.map(fields, function(f): string
				return tostring(row[f])
			end),
			" "
		)
	end)
end

-- Runs a producer until it first uses jig, with a source that has only this file
local function producer(b: Build, name: string, file: string, text: string, args: { [string]: string }): () -> ()
	local source = (b.cwd / name):mkdir();
	(source / file):write(text)
	local all = table.clone(args)
	all.source, all.root = source.text, "."
	local run = (require :: any)(`@builder/fetch/{name}`)
	return function()
		run(b, all)
	end
end

local CARGO_LOCK = [==[
[[package]]
name = "app"
version = "0.1.0"
[[package]]
name = "a"
version = "1.0.0+x"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "abcd"
]==]

local function cargo(b: Build, t: Check)
	local lock = b.toml.decode(CARGO_LOCK)
	local rows = crates.locked(lock, "n/")
	t.eq("cargo: a workspace member is not fetched", shown(rows, "dir", "sha256"), { "n/a-1.0.0+x abcd" })
	t.eq("cargo: url", rows[1].url, "https://static.crates.io/crates/a/a-1.0.0+x.crate")
	lock.package[2].source = "git+https://e.org/a#1"
	t.fails("cargo: a git source stops", "unsupported sources: a (git+https://e.org/a#1)", function()
		crates.locked(lock, "")
	end)
end

local function npm(b: Build, t: Check)
	-- In workspaces the link entry points to a directory
	local packages = b.json.decode [[{
			"node_modules/a": {"resolved": "https://r/a.tgz", "integrity": "sha512-x"},
			"node_modules/b/node_modules/a": {"resolved": "https://r/a.tgz", "integrity": "sha512-x"},
			"node_modules/bundled": {"version": "1.0.0", "inBundle": true},
			"node_modules/@o/w": {"resolved": "packages/w", "link": true},
			"packages/w": {"name": "@o/w"}
		}]]
	t.eq("npm: a tarball once, no link, nothing bundled", shown(locks.npm(packages), "file", "url"), {
		"a.tgz https://r/a.tgz",
	})
	locks.npm_relock(packages, { ["https://r/a.tgz"] = "/s/a.tgz" })
	t.eq("npm: resolved is the store path", packages["node_modules/b/node_modules/a"].resolved, "file:/s/a.tgz")
	t.eq("npm: link keeps its resolved", packages["node_modules/@o/w"].resolved, "packages/w")
	t.fails("npm: a git dependency stops", "(git/file) for: node_modules/g", function()
		locks.npm(b.json.decode '{"node_modules/g": {"resolved": "git+ssh://x"}}')
	end)
	t.fails("npm: no hash stops", "no `integrity` for: node_modules/g", function()
		locks.npm(b.json.decode '{"node_modules/g": {"resolved": "https://x/y"}}')
	end)
	for _, version in { 1, 4 } do
		local run = producer(b, "npm", "package-lock.json", `\{"lockfileVersion": {version}}`, {})
		t.fails(`npm: version {version} stops`, `package-lock.json has version {version}, supported: 2, 3`, run)
	end
	t.fails("a package id without version stops", 'no version in the package id "a"', function()
		npm_registry.split_id "a"
	end)
end

local PNPM = [[
lockfileVersion: '9.0'
packages:
  '@s/a@1.0.0':
    resolution: {integrity: sha512-a}
  '@s/a@1.0.0-dup':
    resolution: {integrity: sha512-d, tarball: https://other.org/@s/a/-/a-1.0.0.tgz}
  b@2.0.0:
    resolution: {integrity: sha512-b, tarball: https://npm.jsr.io/~/11/b.tgz}
]]
-- pnpm 11 can write this extra document before the lock file proper
local PNPM_ENV = [[
---
lockfileVersion: '9.0'
importers:
  .:
    configDependencies:
      '@o/plugin': {specifier: ^7.0.0, version: 7.0.0}
packages:
  '@o/plugin@7.0.0':
    resolution: {integrity: sha512-p}
  plugin-linux@7.0.1:
    resolution: {integrity: sha512-l}
  pnpm@12.0.0:
    resolution: {integrity: sha512-m}
snapshots:
  '@o/plugin@7.0.0':
    optionalDependencies:
      plugin-linux: 7.0.1
---
]]
local function pnpm(b: Build, t: Check)
	local function files(text: string): { string }
		return shown(locks.pnpm(b.yaml.decode(text)), "file", "integrity")
	end
	local own = { "@s/a/-/a-1.0.0.tgz sha512-a", "~/11/b.tgz sha512-b" }
	t.eq("pnpm: one file for each path on a registry", files(PNPM), own)
	-- pnpm install fetches configDependencies and their optionalDependencies from the registry
	local config = { "@o/plugin/-/plugin-7.0.0.tgz sha512-p", "plugin-linux/-/plugin-linux-7.0.1.tgz sha512-l" }
	t.eq("pnpm: configDependencies of the env document", files(PNPM_ENV .. PNPM), lists.concat(own, config))
	t.fails("pnpm: the version is that of the project's document", "version 6.0, only 9.x", function()
		files(PNPM_ENV .. "lockfileVersion: '6.0'\n")
	end)
	t.fails("pnpm: a git dependency stops", "resolution) for: g@https://x/y", function()
		files "lockfileVersion: '9.0'\npackages:\n  g@https://x/y:\n    resolution: {commit: abc, type: git}\n"
	end)
end

local YARN = [[
# yarn lockfile v1


"@s/a@^1", "@s/a@^1.2":
  version "1.2.0"
  resolved "https://registry.yarnpkg.com/@s/a/-/a-1.2.0.tgz#abc"
  integrity sha512-a
  dependencies:
    integrity "^1"
    resolved "^2"

b@^2:
  version "2.0.0"
  resolved "https://registry.yarnpkg.com/b/-/b-2.0.0.tgz#abc"
  integrity sha512-b

b@npm:^2:
  version "2.0.0"
  resolved "https://registry.npmjs.org/b/-/b-2.0.0.tgz"
  integrity sha512-b

"w@link:./w":
  version "0.0.0"
]]

local function yarn(_: Build, t: Check)
	-- This also checks that a dependency can have the name of a field, and that an entry without `resolved` is
	-- not fetched
	t.eq("yarn: one file for each name in the mirror", shown(locks.yarn(YARN), "file", "url", "integrity"), {
		"@s-a-1.2.0.tgz https://registry.yarnpkg.com/@s/a/-/a-1.2.0.tgz sha512-a",
		"b-2.0.0.tgz https://registry.yarnpkg.com/b/-/b-2.0.0.tgz sha512-b",
	})
	local function stops(what: string, message: string, text: string)
		t.fails(`yarn: {what}`, message, function()
			locks.yarn(text)
		end)
	end
	stops("berry stops", "yarn berry", "__metadata:\n  version: 6\n")
	stops("a git dependency stops", "(git/github/file) for: g@x", 'g@x:\n  resolved "https://github.com/x/g.git#a"\n')
	stops("no hash stops", "yarn 1.x) for: g@x", 'g@x:\n  resolved "https://r/g.tgz#a"\n')
end

local function bun(b: Build, t: Check)
	-- Workspace members are just ["name@workspace:path"]
	local rows = locks.bun(b.json.decode [[{
			"@s/a": ["@s/a@4.0.0", "", {}, "sha512-xx"],
			"b": ["b@1.0.0", "https://npm.corp.org/", {}, "sha512-b"],
			"@s/a/b": ["b@1.0.0", "https://npm.corp.org/", {}, "sha512-b"],
			"app": ["app@workspace:packages/app"]
		}]])
	t.eq("bun: each package once, no workspace member", shown(rows, "id", "dir", "url"), {
		"@s/a@4.0.0 p/@s+a@4.0.0 https://registry.npmjs.org/@s/a/-/a-4.0.0.tgz",
		"b@1.0.0 p/b@1.0.0 https://npm.corp.org/b/-/b-1.0.0.tgz",
	})
	t.fails("bun: a git dependency stops", "(git/github/file dependency) for: g@github:x/g#1", function()
		locks.bun(b.json.decode '{"g": ["g@github:x/g#1", {}, "x-g-1"]}')
	end)
	local v4 = producer(b, "bun", "bun.lock", '{"lockfileVersion": 4, "packages": {}}', {})
	t.fails("bun: a new version stops", "bun.lock has version 4, supported: 0, 1, 2, 3", v4)
end

local function deno(b: Build, t: Check)
	-- npm keys are "<name>@<version>[_<peer>@<version>...]", and names may contain "_"
	local function key(text: string, name: string, version: string)
		local id = locks.deno_npm_id(text)
		t.eq(`deno: npm key {text}`, { id.name, id.version }, { name, version })
	end
	key("vite@5.0.0_@types+node@20.0.0", "vite", "5.0.0")
	key("a_b@1.0.0_c_d@2.0.0", "a_b", "1.0.0")
	for _, version in { "3", "6" } do
		local run = producer(b, "deno", "deno.lock", `\{"version": "{version}"}`, {})
		t.fails(`deno: version {version} stops`, `deno.lock has version {version}, supported: 4, 5`, run)
	end
end

local function go(b: Build, t: Check)
	local sums = "a.org/B/v3 v3.1.0+incompatible h1:x=\na.org/B/v3 v3.1.0+incompatible/go.mod h1:y=\n"
	sums ..= "only.mod/x v1.0.0/go.mod h1:z=\n\n"
	t.eq("go: a module once, also with only its go.mod", shown(locks.go_sum(sums), "key"), {
		"a.org/B/v3@v3.1.0+incompatible",
		"only.mod/x@v1.0.0",
	})
	t.eq("go: proxy-case, in versions too", locks.proxy_case "a.org/Bc@v1.0.0-RC1", "a.org/!bc@v1.0.0-!r!c1")
	local hashes = b.cwd / "go.toml"
	hashes:write '[go]\n"a.org/B/v3@v3.1.0+incompatible" = { mod = "sha256-x" }\n'
	local missing = producer(b, "go", "go.sum", sums, { locks = hashes.text })
	t.fails("go: a module that is not in locks/ stops", "only.mod/x@v1.0.0", missing)
	t.fails("go: a module without its zip in locks/ stops", "a.org/B/v3@v3.1.0+incompatible (zip)", missing)
end

local function gems(_: Build, t: Check)
	-- The app's own PATH gem has no sha256. Lines after the section do not belong to it
	local text = [[
PATH
  remote: .
  specs:
    myapp (1.2.3)

GEM
  specs:

CHECKSUMS
  myapp (1.2.3)
  rake (13.0.0) sha256=SHA
  nokogiri (1.0-x86_64-linux) sha256=SHA

BUNDLED WITH
  late (1.0) sha256=SHA
]]
	local rows = locks.gems(strings.replace(text, "SHA", SHA))
	t.eq("gems: name, version, platform", shown(rows, "name", "version", "platform"), {
		"rake 13.0.0 ",
		"nokogiri 1.0 x86_64-linux",
	})
	-- A gem in a project directory is part of the source, one from git is not available anywhere
	local function sources(kind: string): string
		local text = [[
KIND
  remote: x
  specs:
    own (1.0)
      rake (~> 13)
    other (2.0)

GEM
  specs:
    rake (13.0.0)

CHECKSUMS
  other (2.0)
  own (1.0)
  rake (13.0.0) sha256=SHA
]]
		return strings.replace(strings.replace(text, "KIND", kind), "SHA", SHA)
	end
	t.eq("gems: those of PATH are not fetched", shown(locks.gems(sources "PATH"), "name"), { "rake" })
	local function stops(what: string, message: string, text: string)
		t.fails(`gems: {what} stops`, message, function()
			locks.gems(text)
		end)
	end
	stops("a git dependency", "for: other, own", sources "GIT")
	stops("a dependency of a PATH gem without hash", "for: rake", (string.gsub(sources "PATH", " sha256=%x+", "")))
	t.fails(
		"gems: a lock without checksums stops",
		"`bundle lock --add-checksums` (Bundler >= 2.6) adds one",
		function()
			locks.gems "GEM\n"
		end
	)
end

local function mix(_: Build, t: Check)
	local INNER = string.rep("cd", 32)
	local function entry(tail: string): string
		return `"app": \{:hex, :hex_name, "1.0.0", "{INNER}", [:mix], [\{:b, "~> 1", [hex: :b, repo: "hexpm"]}]{tail}},`
	end
	local good = entry(`, "hexpm", "{SHA}"`)
	-- The outer hash covers the whole file
	local want = { `hex_name 1.0.0 {SHA}` }
	t.eq("mix: package", shown(locks.mix(`%\{\n  {good}\n}\n`), "name", "version", "sha256"), want)
	local function stops(what: string, message: string, line: string)
		t.fails(`mix: {what} stops`, message, function()
			locks.mix(`%\{\n  {line}\n}\n`)
		end)
	end
	stops("a git dependency", "not from hexpm: g", '"g": {:git, "https://e.org/g", "abc", []},')
	stops("no outer hash", "no outer hash, which hex >= 0.20 writes, for: app", entry ', "hexpm"')
end

local function rebar(_: Build, t: Check)
	-- rebar3 breaks entries that are longer than 80 columns
	local function lock(packages: string, hashes: string): string
		return `\{"1.2.0",\n[{packages}]}.\n[\n\{pkg_hash,[\n]},\n\{pkg_hash_ext,[\n{hashes}]}\n].\n`
	end
	local function hash(app: string): string
		return ` \{<<"{app}">>, <<"{SHA:upper()}">>}`
	end
	local a = '{<<"a">>,{pkg,<<"a">>,<<"1.0.0">>},0}'
	local wrapped = '{<<"app">>,\n  {pkg,<<"hex_name">>,\n       <<"2.0.0">>},\n  0}'
	local rows = locks.rebar(lock(`{a},\n {wrapped}`, `{hash "a"},\n{hash "app"}`))
	t.eq("rebar: also wrapped, and named unlike its app", shown(rows, "name", "version", "sha256"), {
		`a 1.0.0 {SHA}`,
		`hex_name 2.0.0 {SHA}`,
	})
	t.eq("rebar: nothing locked", #locks.rebar "[].\n", 0)

	local function stops(what: string, message: string, text: string)
		t.fails(`rebar: {what} stops`, message, function()
			locks.rebar(text)
		end)
	end
	local git = '{<<"dep">>,\n  {git,"https://e.org/g",{ref,"01"}},0}'
	stops("a git dependency", "non-hex entries: dep", lock(`{a},\n {git}`, hash "a"))
	stops("no outer hash", "no pkg_hash_ext entry for: hex_name", lock(`{a},{wrapped}`, hash "a"))
	stops("a lock from before the outer hashes", "rebar.lock has no pkg_hash_ext, ", `[{a}].\n`)
end

local PYTHON = {
	python_full_version = "3.14.7",
	python_version = "3.14",
	sys_platform = "linux",
	implementation_name = "cpython",
	extra = "",
}

-- Markers as uv writes them
local function markers(_: Build, t: Check)
	local function marker(what: string, text: string, want: boolean)
		t.eq(`pep508: {what}`, pep508.evaluate(text, PYTHON), want)
	end
	marker("wildcard ==", "python_full_version == '3.14.*'", true)
	marker("numbers, not texts", "python_version > '3.9'", true)
	marker("compatible release", "python_full_version ~= '3.14.2'", true)
	marker("not in", "sys_platform not in 'linux darwin'", false)
	marker("and before or", "sys_platform == 'linux' or sys_platform == 'x' and sys_platform == 'y'", true)
	marker("a variable's name in quotes is a text", "extra == 'extra'", false)
	local function stops(what: string, message: string, text: string)
		t.fails(`pep508: {what}`, message, function()
			pep508.evaluate(text, PYTHON)
		end)
	end
	stops(
		"unknown variable is an error, not false",
		"unknown marker variable platform_version",
		"platform_version == 'x' or sys_platform == 'linux'"
	)
	stops("open parenthesis", "cannot parse", "(sys_platform == 'linux'")
end

local UV_LOCK = [==[
version = 1
[[package]]
name = "my-app"
version = "0"
source = { editable = "." }
dependencies = [
  { name = "numpy" },
  { name = "six", marker = "python_version < '3'" },
  { name = "native", extra = ["fast"] },
  { name = "local" },
]
[package.optional-dependencies]
web = [{ name = "six" }]
[[package]]
name = "numpy"
version = "2.0.2"
resolution-markers = ["python_full_version < '3.10'"]
[[package]]
name = "numpy"
version = "2.2.6"
resolution-markers = ["python_full_version >= '3.10'"]
dependencies = [{ name = "pinned", version = "2" }]
[[package]]
name = "pinned"
version = "1"
[[package]]
name = "pinned"
version = "2"
[[package]]
name = "six"
version = "1"
[[package]]
name = "native"
version = "1"
[package.optional-dependencies]
fast = [{ name = "fastdep" }]
[[package]]
name = "fastdep"
version = "1"
# a dynamic version: uv writes none
[[package]]
name = "local"
source = { directory = "libs/local" }
]==]

local function uv_closure(b: Build, t: Check)
	local lock = b.toml.decode(UV_LOCK).package
	local function names(extras: { string }, vars: { [string]: string }): { string }
		return shown(uv.closure(lock, lock[1], extras, vars), "name", "version")
	end
	t.eq(
		"uv: fork by resolution-markers, pin of an edge, false marker, extra of an edge, dynamic version",
		names({}, PYTHON),
		{
			"numpy 2.2.6",
			"native 1",
			"local nil",
			"pinned 2",
			"fastdep 1",
		}
	)
	t.ok("uv: extras of the project", table.find(names({ "web" }, PYTHON), "six 1") ~= nil)
	local other = table.clone(PYTHON)
	other.python_full_version = "x"
	t.fails("uv: a fork that no marker picks stops", "pick 0 of them", function()
		names({}, other)
	end)
	t.eq("uv: the project by its normal name", uv.project({ lock[6] }, { project = { name = "Six" } }).name, "six")
end

local function uv_artefacts(_: Build, t: Check)
	local function pick(what: string, want: string, files: { string }, force: boolean?)
		local function file(name: string): any
			return { url = `https://f.org/{name}`, hash = "sha256:x" }
		end
		local wheels, sdist = {}, nil :: any
		for _, name in files do
			if name:match "%.whl$" then
				table.insert(wheels, file(name))
			else
				sdist = file(name)
			end
		end
		local got = uv.artefact(
			{ name = "n", version = "1", source = { registry = "r" }, wheels = wheels, sdist = sdist },
			{
				force_sdist = force == true,
				prefer_sdist = false,
				python_version = "3.14.7",
				cpu = "x86_64",
			}
		)
		t.eq(`uv: {what}`, strings.basename(got.url), want)
	end
	local SDIST, PURE = "n-1.tar.gz", "n-1-py3-none-any.whl"
	local OURS, STABLE = "n-1-cp314-cp314-manylinux_2_17_x86_64.whl", "n-1-cp310-abi3-linux_x86_64.whl"
	pick("a wheel before the sdist", PURE, { SDIST, PURE })
	pick("the wheel of our python before a stable one", OURS, { STABLE, OURS })
	pick("a stable abi of an older python", STABLE, { SDIST, STABLE })
	pick("not that of a newer one", SDIST, { SDIST, "n-1-cp315-abi3-linux_x86_64.whl" })
	pick("not musl", SDIST, { SDIST, "n-1-cp314-cp314-musllinux_1_2_x86_64.whl" })
	pick("not another cpu", SDIST, { SDIST, "n-1-cp314-cp314-manylinux_2_17_aarch64.whl" })
	-- Wheels that link one of our libraries are built from source, pure wheels are not
	pick("sdist forced", SDIST, { SDIST, OURS }, true)
	pick("sdist forced, but the wheel is pure", PURE, { SDIST, PURE }, true)
	t.fails("uv: nothing that runs here stops", "no wheel for cp3.14.7 linux/x86_64 and no sdist", function()
		pick("", "", { "n-1-cp314-cp314-win_amd64.whl" })
	end)
end

local function pypi(b: Build, t: Check)
	local args = { pythonVersion = "3.14.7", cpu = "x86_64", environ = "{}" }
	args.extras, args.groups, args.sdist, args.prefer = "", "", "", "wheel"
	local lock = [==[
version = 1
[[package]]
name = "app"
version = "0"
source = { virtual = "." }
dependencies = [{ name = "g" }]
[[package]]
name = "g"
version = "1"
source = { git = "https://e.org/g?rev=1#abc" }
]==]
	for what, git in
		{ ["no git source at all"] = "", ["another git source"] = "o=/nix/store/o" } :: { [string]: string }
	do
		args.git = git
		local run = producer(b, "pypi", "uv.lock", lock, args)
		t.fails(`pypi: {what}`, "g is a git source nix/python.nix did not fetch", run)
	end
	for what, text in { ["nil"] = "[[package]]\nname = 'x'\n", ["2"] = "version = 2\n" } :: { [string]: string } do
		local run = producer(b, "pypi", "uv.lock", text, args)
		t.fails(`pypi: version {what} stops`, `uv.lock has version {what}, supported: 1`, run)
	end
end

local function url_parts(_: Build, t: Check)
	local u = urls.parse "HTTPS://user@R.org:443/a/./x/../b c%2B1.tgz?q=1#f"
	t.eq("url: host, port and path are normal", { u.host, u.port, u.path }, { "r.org", "", "/a/b%20c%2B1.tgz" })
	t.eq("url: name of the file", urls.decode(strings.basename(u.path)), "b c+1.tgz")
end

return function(b: Build, t: Check)
	cargo(b, t)
	npm(b, t)
	pnpm(b, t)
	yarn(b, t)
	bun(b, t)
	deno(b, t)
	go(b, t)
	gems(b, t)
	mix(b, t)
	rebar(b, t)
	markers(b, t)
	uv_closure(b, t)
	uv_artefacts(b, t)
	pypi(b, t)
	url_parts(b, t)
end
