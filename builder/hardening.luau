--!strict
-- Hardening flags under their nixpkgs names, on by default. A package can turn them off with
-- `cc.hardening.<name> = false` or `cc.hardening = false`, and nix/platforms.nix turns off what a cpu does not
-- support. Control-flow protection (CET, BTI) depends on the cpu and is part of `march` there
local lists = require "./lists"
local types = require "./types"

-- Keyed by cflags, cxxflags and ldflags
export type Flags = { [string]: { string } }

-- `elf` marks features of the ELF linker and loader. lld-link and ld64 have no -z, and PE and Mach-O have no
-- PLT or RELRO
local FLAGS: { { name: string, kind: string, elf: boolean?, flags: { string } } } = {
	{ name = "fortify", kind = "cflags", flags = { "-D_FORTIFY_SOURCE=3" } },
	{ name = "stackprotector", kind = "cflags", flags = { "-fstack-protector-strong" } },
	{ name = "stackclashprotection", kind = "cflags", elf = true, flags = { "-fstack-clash-protection" } },
	{ name = "trivialautovarinit", kind = "cflags", flags = { "-ftrivial-auto-var-init=zero" } },
	{ name = "format", kind = "cflags", flags = { "-Wformat", "-Wformat-security", "-Werror=format-security" } },
	{ name = "strictoverflow", kind = "cflags", flags = { "-fwrapv" } },
	{ name = "strictflexarrays", kind = "cflags", flags = { "-fstrict-flex-arrays=1" } },
	{ name = "zerocallusedregs", kind = "cflags", flags = { "-fzero-call-used-regs=used-gpr" } },
	{ name = "noplt", kind = "cflags", elf = true, flags = { "-fno-plt" } },
	{
		name = "libcxxhardening",
		kind = "cxxflags",
		flags = { "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST" },
	},
	{ name = "relro", kind = "ldflags", elf = true, flags = { "-Wl,-z,relro" } },
	{ name = "bindnow", kind = "ldflags", elf = true, flags = { "-Wl,-z,now" } },
	{ name = "relr", kind = "ldflags", elf = true, flags = { "-Wl,-z,pack-relative-relocs" } },
	{ name = "noexecstack", kind = "ldflags", elf = true, flags = { "-Wl,-z,noexecstack" } },
	{ name = "asneeded", kind = "ldflags", elf = true, flags = { "-Wl,--as-needed" } },
}

local hardening = {}

function hardening.enabled_flags(platform: types.Platform, cc: types.Cc): Flags
	local out: Flags = { cflags = {}, cxxflags = {}, ldflags = {} }
	local choice = cc.hardening
	if choice == false then
		return out
	end
	local package = (choice or {}) :: { [string]: boolean }
	local known = lists.map(FLAGS, function(f)
		return f.name
	end)
	local unknown = lists.without(lists.keys(package), known)
	assert(#unknown == 0, `cc.hardening: unknown {table.concat(unknown, ", ")}, known: {table.concat(known, " ")}`)

	for _, f in FLAGS do
		local on: boolean? = platform.binfmt == "elf" or not f.elf
		for _, says in { platform.hardening, package } do
			if says[f.name] ~= nil then
				on = says[f.name]
			end
		end
		if on then
			out[f.kind] = lists.concat(out[f.kind], f.flags)
		end
	end
	return out
end

return hardening
