--!strict
-- A program can run a helper by its full path but pass only the base name as argv[0], as gnupg does with
-- gpg-agent. The launcher must then find its record through the file that the kernel ran (AT_EXECFN), not
-- through PATH, and pass argv[0] on unchanged
local check = require "@builder/check"
local strings = require "@builder/strings"
local types = require "@builder/types"

return function(b: types.Build, t: check.Check)
	local hello, exec_as = t.pkg / "bin/hello", t.pkg / "libexec/exec-as"
	t.ok("bin/hello is a launcher", hello.kind == "link" and (t.pkg / "bin/.hello.launch"):exists())

	local function run_as(what: string, file: types.Text, argv0: string, want: string, cwd: types.Path, path: string?)
		local r = b.try { exec_as, file, argv0, cwd = cwd, env = { PATH = path or "" } }
		t.ok(`{what} runs: {r.out}{r.err}`, r.code == 0)
		t.eq(what, r.out, `{want}\n`)
	end

	-- Not on PATH, once by full path and once by a relative one
	local root = b.path "/"
	run_as("full path, bare argv[0]", hello, "hello", "hello hello", root)
	run_as("relative path, bare argv[0]", "bin/hello", "hello", "hello hello", t.pkg)
	-- The file that ran wins over another program of the same name on PATH
	local decoy = (b.cwd / "decoy"):mkdir()
	local other = decoy / "hello"
	other:write "#!/bin/sh\necho decoy\n"
	other:make_executable()
	run_as("a decoy on PATH is not taken", hello, "hello", "hello hello", root, decoy.text)
	-- A path in argv[0] still selects the record
	run_as("argv[0] with a slash", hello, hello.text, `hello {hello}`, root)
	-- The usual case, found on PATH. A shell passes the bare name as argv[0]
	local r = b.try { "sh -c hello", env = { PATH = `{hello.parent}:{b.env.PATH}` } }
	t.ok(`found on PATH: {r.out}{r.err}`, r.code == 0 and strings.starts(r.out, "hello "))
end
