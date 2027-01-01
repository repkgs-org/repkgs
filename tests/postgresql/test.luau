--!strict
-- bin/initdb is a symlink to the launcher in another package. PostgreSQL finds bin/postgres, share/ and lib/
-- from the path of the running program, so it must not resolve that symlink (launcher-exec-path.patch). The
-- user namespace is needed because initdb and postgres refuse to run as uid 0
local check = require "@builder/check"
local lists = require "@builder/lists"
local strings = require "@builder/strings"
local types = require "@builder/types"

local w = strings.words

return function(b: types.Build, t: check.Check)
	local bin = t.pkg / "bin"
	local bindir = b.output { "env -i ? --bindir", bin / "pg_config" }
	t.ok(`pg_config names its own bin: {bindir}`, b.path(bindir):real() == bin:real())

	local user = lists.concat(
		{ "env", "-i", "LC_ALL=C", `{b.env.util}/bin/unshare` },
		w "--user --map-user=1000 --map-group=1000"
	)

	-- Also through a link in another directory, as in a profile
	local link = b.cwd / "initdb-link"
	link:link(bin / "initdb")
	local init = b.try { user, link, w "-D data -U t --no-sync" }
	t.ok(`initdb makes a database: {init.out}{init.err}`, init.code == 0)

	local query = b.try {
		user,
		bin / "postgres",
		w "--single -D data postgres",
		input = "select 'answer ' || 6 * 7;\n",
	}
	t.ok(`the server answers: {query.out}{query.err}`, query.code == 0 and strings.has(query.out, "answer 42"))
end
