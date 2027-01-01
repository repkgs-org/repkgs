--!strict
-- A search must fail on an unreadable file instead of reporting no match, or checks based on it would pass by
-- mistake
local check = require "@builder/check"
local core = require "@builder/core"
local finish = require "@builder/finish"
local lists = require "@builder/lists"
local types = require "@builder/types"

return function(b: types.Build, t: check.Check)
	local dir = (b.cwd / "tree"):mkdir();
	(dir / "hit"):write "names /the/prefix";
	(dir / "miss"):write "names nothing"
	local found = lists.map(dir:naming "/the/prefix", function(f: types.Path): string
		return f.rel
	end)
	t.eq("hit", found, { "hit" })
	t.eq("no match is an empty list", #dir:naming "/elsewhere", 0)

	-- prepare: an unreadable script
	local src = (b.cwd / "src"):mkdir()
	local script = src / "script"
	script:write "#!/usr/bin/env sh\n"
	b.run { "chmod", "111", script }
	t.fails("an unreadable file stops the search", "script", function()
		src:naming "/elsewhere"
	end)
	t.fails("fix_shebangs stops", "script", function()
		core.fix_shebangs(b, src)
	end)

	-- finish: a file with mode 0111 (as in sudo) must not escape the check for the install prefix
	b.store, b.out, b.dest, b.debug = b.cwd, b.cwd / "out", b.cwd / "dest", b.cwd / "debug"
	b.platform = { binfmt = "elf", ext = { exe = "" }, launch = b.cwd / "launch" } :: any
	-- "ldso" skips the steps that would need programs on it
	b.spec = { name = "x", version = "1", debug = false, prebuilt = "ldso" } :: any
	local secret = b.out / "share/secret"
	secret:write(`root={b.out}`)
	b.run { "chmod", "111", secret }
	t.fails("unreadable file is checked", "not relocatable: 1 files name the install prefix", function()
		finish.build(b, nil)
	end)
end
