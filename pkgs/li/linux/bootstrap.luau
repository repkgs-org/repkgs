--!strict
-- Installs the kernel's userspace headers with its own `make headers`
local lib = require "../../../bootstrap/lib"
local lists = require "../../../builder/lists"

return function(b: lib.Recipe)
	local src = lib.unpack(b, "linux")
	b.cwd = src
	-- HOSTCC builds helpers such as unifdef for the build machine. In stage0 there is no cc yet, so use clang
	-- directly
	local hostcc = if b.which "cc"
		then "cc"
		else table.concat(lists.concat({ "clang" }, lib.ccflags(b), { "-static-pie" }), " ")
	local sh = b.tool "sh"
	-- stylua: ignore
	b.run {
		"make", "-j", tostring(b.njobs), "headers", `ARCH={b.attrs.karch}`, `HOSTCC={hostcc}`, `SHELL={sh}`,
		`CONFIG_SHELL={sh}`,
	}
	-- `make headers_install` would need rsync
	lib.copy_tree(src / "usr/include", b.out / "include", "*.h")
	b.log("linux-headers", `{#(b.out / "include"):files()} headers`)
end
