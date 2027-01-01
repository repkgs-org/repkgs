--!strict
local lists = require "@builder/lists"
local strings = require "@builder/strings"
local types = require "@builder/types"

local w = strings.words

type Build = types.Build

local qemu = {}

local TARGETS = w [[
	aarch64-linux-user loongarch64-linux-user ppc64le-linux-user riscv64-linux-user x86_64-linux-user
]]

-- Needed only to install qemu's own python package, which the functional tests use
local UNUSED = w "qemu setuptools wheel pip"

function qemu.configure(b: Build)
	local deps = b.src / "pythondeps.toml"
	local kept = lists.filter(deps:lines(), function(line: string)
		return not table.find(UNUSED, line:match '^"([^"]*)" =' or "")
	end)
	deps:write(table.concat(kept, "\n"))
	-- configure only does a cross build when --cross-prefix is given
	b.env.PKG_CONFIG = "pkg-config"
	local cross: { string } = {}
	if b.platform.cross then
		cross = { `--cross-prefix={b.platform.gnuTriple}-`, `--host-cc={b.env.CC_FOR_BUILD}` }
	end
	b.run {
		{ b.tool "sh", b.src / "configure" },
		-- The prefix is only a template, because get_relocated_path() resolves it relative to the binary
		w "--prefix=/usr --disable-download --without-default-features --enable-linux-user",
		w "--disable-system --disable-tools --disable-docs --disable-werror",
		`--target-list={table.concat(TARGETS, ",")}`,
		`--python={b.tool "python3"}`,
		cross,
		cwd = b.build,
	}
end

function qemu.build(b: Build)
	b.run { "ninja -C ? -j?", b.build, b.njobs }
end

-- Install through ninja, because qemu configured with its own copy of meson
function qemu.install(b: Build)
	b.run { "ninja -C ? install", b.build, env = { DESTDIR = `{b.build}/dest` } };
	(b.build / "dest/usr"):copy(b.out);
	-- Firmware and keymaps are for system emulation. --disable-install-blobs would also drop the vdso
	(b.out / "share/qemu"):remove()
end

return qemu
