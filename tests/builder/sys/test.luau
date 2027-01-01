--!strict
-- Runs builder/sys_libs.luau on the lock files in this directory
local check = require "@builder/check"
local lists = require "@builder/lists"
local sys_libs = require "@builder/sys_libs"
local types = require "@builder/types"

return function(b: types.Build, t: check.Check)
	t.eq("wanted: union over Cargo.lock, go.sum, Gemfile.lock", sys_libs.wanted(b, t.fixtures, nil), {
		"libyaml",
		"openssl",
		"sqlite",
	})
	b.src = t.fixtures
	b.spec.sys = { "libyaml", "openssl", "sqlite" }
	sys_libs.check(b, ".")
	b.spec.sys = nil
	sys_libs.check(b, ".")
	b.spec.sys = { "openssl" }
	t.fails("check: stale pin", "the lock can link libyaml, sqlite, missing from [pin] sys", function()
		sys_libs.check(b, ".")
	end)

	-- A workspace below the top, as in rust
	b.src = b.cwd / "source"
	(b.src / "tools/cargo"):mkdir();
	(b.src / "Cargo.lock"):write '[[package]]\nname = "openssl-sys"\n';
	(b.src / "tools/cargo/Cargo.lock"):write '[[package]]\nname = "libssh2-sys"\n'
	local dirs = { ".", "tools/cargo" }
	t.eq("wanted: only the top", sys_libs.wanted(b, b.src, nil), { "openssl" })
	t.eq("wanted: all lock_dirs", sys_libs.wanted(b, b.src, dirs), { "libssh2", "openssl" })
	t.fails("wanted: a directory without a lock file", "lock_dirs in sources.toml: no lock file in gone", function()
		sys_libs.wanted(b, b.src, { "gone" })
	end)
	t.fails("check: uptrack does not read this directory", "Add tools/cargo to lock_dirs", function()
		sys_libs.check(b, "tools/cargo")
	end)
	b.spec.lock_dirs = dirs
	t.fails("check: all lock_dirs", "the lock can link libssh2, missing", function()
		sys_libs.check(b, ".")
	end)
	b.spec.sys = { "libssh2", "openssl" }
	sys_libs.check(b, "tools/cargo")

	local function depend(names: { string })
		b.deps = lists.map(names, function(name): any
			return { name = name, root = b.path(`/{name}`) }
		end)
	end
	depend { "openssl", "sqlite", "zlib" }
	local env = sys_libs.env_for(b, "cargo")
	t.eq("env_for cargo", env.OPENSSL_DIR, "/openssl")
	t.ok("env_for: each library present", env.LIBZ_SYS_STATIC ~= nil)
	t.eq("go_tags", sys_libs.go_tags(b), { "libsqlite3" })
	depend { "libyaml" }
	t.eq("env_for: only libraries present", sys_libs.env_for(b, "cargo"), b.json.object {})
	t.eq("gem_build_flags", sys_libs.gem_build_flags(b), b.json.object { { "psych", "--with-libyaml-dir=/libyaml" } })
end
