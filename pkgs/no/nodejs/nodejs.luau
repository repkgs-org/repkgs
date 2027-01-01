--!strict
local lists = require "@builder/lists"
local strings = require "@builder/strings"
local types = require "@builder/types"

local w, when = strings.words, lists.when
local insert = table.insert

type Build = types.Build

local nodejs = {}

-- With an emulator, code generators like mksnapshot are built for the target and run under qemu.
-- --cross-compiling would add gyp's host toolset, which generates a broken ninja file (two rules for
-- js_protocol.stamp)
function nodejs.configure(b: Build)
	local p = b.platform
	local cross: { string } = {}
	if p.cross then
		cross = { `--dest-cpu={p.names.gyp}`, `--dest-os={p.osNames.gyp}` }
		if #p.emulator > 0 then
			insert(cross, "--no-cross-compiling")
			insert(cross, `--emulator={table.concat(p.emulator, " ")}`)
		else
			insert(cross, "--cross-compiling")
		end
	end
	b.run {
		w "python3 configure.py --prefix=/ --ninja",
		w "--shared-zlib --shared-openssl --shared-zstd --shared-brotli",
		w "--shared-libuv --shared-nghttp2 --shared-cares --shared-sqlite",
		w "--with-intl=small-icu --without-corepack",
		cross,
		-- JavaScript under qemu-loongarch64 crashes on a pointer with bits 40..63 set (a bug in V8's JIT or in
		-- TCG), so node_mksnapshot cannot run there. The snapshot only saves startup time
		when(p.cpu == "loongarch64", "--without-node-snapshot"),
		cwd = b.src,
	}
end

function nodejs.build(b: Build)
	b.run { "ninja -C out/Release -j?", b.njobs, cwd = b.src }
end

function nodejs.install(b: Build)
	b.run { "python3 tools/install.py install --dest-dir '' --prefix ? --build-dir out/Release", b.out, cwd = b.src }
end

return nodejs
