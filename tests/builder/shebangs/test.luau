--!strict
local check = require "@builder/check"
local core = require "@builder/core"
local types = require "@builder/types"

return function(b: types.Build, t: check.Check)
	local dir = (b.cwd / "scripts"):mkdir()
	local function text(name: string): string
		return (dir / name):read()
	end
	local cases: { [string]: string } = {
		env = "#!/usr/bin/env sh\necho",
		args = "#! /usr/bin/env sh -e\necho",
		abs = "#!/usr/local/bin/python3 -I\n1",
		sh = "#!/bin/sh\necho",
		body = "#!/bin/sh\n#!/usr/bin/python3 in the body",
		stub = '#!/bin/sh\nexec ruby -x "$0"\n#!/usr/bin/env python3\n1',
		missing = "#!/usr/bin/nonexistent\n",
		relative = "#!/usr/bin/env ./tools/run\n",
		elsewhere = "#!/usr/bin/env /opt/none -x\n",
	}
	for name, content in cases do
		(dir / name):write(content);
		(dir / name):make_executable()
	end
	local sh, python = b.tool "sh", b.tool "python3"
	core.fix_shebangs(b, dir)
	t.eq("env", text "env", `#!{sh}\necho`)
	t.eq("absolute, and no extra line (escript)", text "abs", `#!{python} -I\n1`)
	t.eq("arguments kept", text "args", `#!{sh} -e\necho`)
	t.eq("/bin/sh stays", text "sh", cases.sh)
	t.eq("absolute only on the first line", text "body", cases.body)
	t.eq("env on any line", string.split(text "stub", "\n")[3], `#!{python}`)
	for _, name in { "missing", "relative", "elsewhere" } do
		t.eq("not on PATH: untouched", text(name), cases[name])
	end
	b.run { dir / "args" }

	-- Written by a build system after prepare (pyapp entry points), so undo_shebangs must leave it alone
	local generated = `#!{sh}\nimport sys`
	(dir / "generated"):write(generated)
	core.undo_shebangs(b, dir)
	for name, content in cases do
		t.eq(`undo {name}`, text(name), content)
	end
	t.eq("generated stays", text "generated", generated)
	-- An npm package without dependencies has no node_modules
	core.fix_shebangs(b, b.cwd / "absent")
end
