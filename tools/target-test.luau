#!/usr/bin/env luau-host
--!strict
-- Runs cross-built packages on a real machine through .github/workflows/target-test.yaml:
--   tools/target-test x86_64-windows-gnu jq curl zstd
-- Builds them, uploads the closure as a release asset, starts the workflow with `bin/<x> --version` or
-- tests.version for each package, and follows the run
local cli = require "./cli"
local lists = require "../builder/lists"
local strings = require "../builder/strings"
local types = require "../builder/types"

type Build = types.Build

local REPO = "Mic92/repkgs"
local TAG = "target-test"
local RUNNER: { [string]: string } = {
	["x86_64-windows-gnu"] = "windows-latest",
	["x86_64-windows-msvc"] = "windows-latest",
	["aarch64-windows-msvc"] = "windows-11-arm",
	["aarch64-macos"] = "macos-latest",
	["x86_64-macos"] = "macos-13",
	["aarch64-linux"] = "ubuntu-24.04-arm",
	["aarch64-linux-musl"] = "ubuntu-24.04-arm",
}

local SPEC = [[
{ root, platform, attr }:
let p = (import root { inherit platform; }).${attr}; in {
  version = p.version;
  test = p.spec.tests.version or true;
  bin = p.spec.bin or [ ];
}
]]

-- Wraps a shell command to run here, or in the copy of the repository on `remote`
local function shell(b: Build, remote: string?, script: string): types.Program
	if remote then
		-- ssh passes a single string to the user's login shell, whichever that is
		local quoted = strings.replace(script, "'", "'\\''")
		return { "ssh", remote, `cd /scratch/{b.env.USER}/{b.cwd.name} && bash -c '{quoted}'` }
	end
	return { "bash", "-c", script }
end

-- The same command as the version check of finish.luau: the first of `bin`, or bin/<name> if it exists. A
-- library is only listed
local function command(b: Build, remote: string?, platform: string, attr: string, out: string): string
	local exe = if strings.has(platform, "windows") then ".exe" else ""
	local which = { "--argstr", "platform", platform, "--argstr", "attr", attr }
	local spec =
		b.json.decode(b.output { "nix-instantiate --eval --json --strict -E ? --arg root ? ?", SPEC, b.cwd, which })
	local bin: { string } = spec.bin
	if #bin == 0 and b.try(shell(b, remote, `test -e {out}/bin/{attr}{exe}`)).code == 0 then
		bin = { attr }
	end
	if spec.test == false or #bin == 0 then
		return `ls {out}`
	end
	local words = if spec.test == true then { bin[1], "--version" } else strings.words(spec.test)
	if not table.find(bin, words[1]) then
		table.insert(words, 1, bin[1])
	end
	local version = strings.gsub(spec.version, "%-r%d+$", "")
	return `{out}/bin/{words[1]}{exe} {table.concat(words, " ", 2)} | grep -F {version}`
end

local function run(b: Build, args: cli.Args)
	local platform, remote = args.rest[1], args.remote :: string?
	local attrs = lists.slice(args.rest, 2)
	local runner = RUNNER[platform or ""]
	if not runner or #attrs == 0 then
		error("target-test <platform> <attr>…, with a platform of the table in target-test.luau", 0)
	end
	local selected = table.concat(
		lists.map(attrs, function(attr): string
			return `-A {attr}`
		end),
		" "
	)
	local nix_build = b.env.NIX_BUILD or "nix-build"
	local printed = b.output(shell(b, remote, `{nix_build} . {selected} --argstr platform {platform} --no-out-link`))
	local outs = lists.filter(strings.lines(printed), function(line)
		return strings.starts(line, "/nix/store")
	end)
	if #outs ~= #attrs then
		error("build failed", 0)
	end
	local commands: { string } = {}
	for i, attr in attrs do
		table.insert(commands, command(b, remote, platform, attr, outs[i]))
	end

	local tar = b.path(`/tmp/target-test-{platform}.tar.gz`)
	-- -h stores files instead of links, because Git Bash's tar cannot create symlinks. A windows closure can
	-- also contain linux paths (llvm's host/llvm-config)
	local pack = shell(
		b,
		remote,
		`set -o pipefail; nix-store -qR {table.concat(outs, " ")} | grep -v -- '-debug$' | tar -h -C / -czf - -T -`
	)
	pack.stdout = tar
	b.run(pack)

	if b.try({ "gh release view ? -R ?", TAG, REPO }).code ~= 0 then
		local notes = "payloads for .github/workflows/target-test.yaml"
		b.run { "gh release create ? -R ? --prerelease --notes ? --title ?", TAG, REPO, notes, TAG }
	end
	b.run { "gh release upload ? ? -R ? --clobber", TAG, tar, REPO }
	local script = table.concat(commands, "\n")
	print(script)
	local url = `https://github.com/{REPO}/releases/download/{TAG}/{tar.name}`
	local fields = { "-f", `runner={runner}`, "-f", `url={url}`, "-f", `commands={script}` }
	b.run { "gh workflow run target-test.yaml -R ? ?", REPO, fields }
	b.sleep(5)
	local runs = { "-R", REPO, "-w", "target-test.yaml", "-L", "1", "--json", "databaseId" }
	local id = b.json.decode(b.output { "gh run list ?", runs })[1].databaseId
	print(`https://github.com/{REPO}/actions/runs/{id}`)
	b.run { "gh run watch ? -R ? --exit-status", id, REPO }
	for _, line in strings.lines(b.output { "gh run view ? -R ? --log", id, REPO }) do
		-- Each line starts with the job, the step and the time
		if line:find "%f[%w_]run%f[^%w_]" then
			print(strings.gsub(line, "^%S+%s+%S+%s+%S+%s", ""))
		end
	end
end

return function(raw: any, args: { string })
	cli.command(raw, args, "target-test", {
		usage = "[--remote HOST] PLATFORM ATTR…",
		doc = "build packages, run them on a GitHub runner of the platform. From the root of the repository. --remote: "
			.. "build and pack on that host (repository in /scratch/$USER/<folder>). $NIX_BUILD: its nix-build",
		options = { remote = "value" },
		run = run,
	})
end
