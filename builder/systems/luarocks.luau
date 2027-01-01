--!strict
-- Installs a rockspec with `luarocks make`, using $out as the rocks tree and locks/luarocks.toml for
-- dependencies
local core = require "../core"
local strings = require "../strings"
local lists = require "../lists"
local types = require "../types"

local w, when = strings.words, lists.when

type Build = types.Build
type Options = { root: string, deps: string, flags: { string } }

local luarocks = {}

luarocks.options = {
	flags = { default = {}, doc = "extra arguments for luarocks make" },
}

function luarocks.install(b: Build, o: Options)
	local lua = core.dep_root(b, "lua", "rocks run on the target lua")
	b.run {
		w "luarocks make --tree",
		b.out,
		`--only-server={o.deps}`,
		w "--deps-mode one --no-doc",
		{ `LUA_DIR={lua}`, "CFLAGS=-O2 -fPIC" },
		-- luarocks picks link flags for the os it runs on, not for the target
		when(b.platform.os == "macos", "LIBFLAG=-bundle -undefined dynamic_lookup"),
		o.flags,
	}
	-- The wrappers contain luarocks' config directory, which nothing reads at run time, and the absolute path
	-- of the tree. Drop the first and compute the second from the wrapper's own location
	for _, f in b.out:glob "bin/*" do
		local text = strings.gsub(f:read(), "LUAROCKS_SYSCONFDIR='[^']*' ", "", 1)
		text = strings.gsub(text, "\nexec ", '\ntree=$(cd "${0%%/*}/.." && pwd)\nexec ', 1)
		f:write(strings.replace(text, b.out, `'"$tree"'`))
	end
end

return luarocks
