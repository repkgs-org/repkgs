--!strict
-- Extracts MacOSX.sdk from Apple's Command Line Tools package. The output is the SDK directory itself, so
-- `-isysroot $out` works
local lib = require "../../../bootstrap/lib"
local lists = require "../../../builder/lists"
local strings = require "../../../builder/strings"
local types = require "../../../builder/types"
local w = strings.words

type Path = types.Path

-- -stdlib is here because it applies to both languages, so there are no cxxflags. The deployment target is part
-- of the triple, and ld64.lld signs arm64 output itself
local FLAGS = w "-isysroot SYSROOT -resource-dir=SYSROOT/lib/clang -rtlib=compiler-rt -stdlib=libc++ --ld-path=LLD"

-- The payload is "pbzx", u64 flags, then chunks of {u64 flags, u64 size, xz stream} while bit 24 of flags is
-- set. Concatenated xz streams are valid xz, so it is enough to strip the chunk headers
local PBZX = [[
import struct, sys
f, o = open(sys.argv[1], 'rb'), sys.stdout.buffer
assert f.read(4) == b'pbzx'
flags, = struct.unpack('>Q', f.read(8))
while flags & (1 << 24):
    flags, n = struct.unpack('>QQ', f.read(16))
    o.write(f.read(n))
]]

return function(b: lib.Recipe)
	b.cwd = (b.top / "x"):mkdir()
	b.run { "bsdtar -xf ? Payload", b.attrs.src };
	(b.cwd / "pbzx.py"):write(PBZX)
	b.run "python3 pbzx.py Payload | bsdtar -xf - '*/SDKs/MacOSX*.*.sdk/*'"
	local sdks = lists.filter(
		b.cwd:glob("Library/Developer/CommandLineTools/SDKs/MacOSX*.*.sdk", "any"),
		function(d: Path)
			return d.kind == "dir"
		end
	)
	local sdk = assert(sdks[1], `{b.attrs.src}: no MacOSX*.sdk in it`)
	b.log("sdk", `{sdk.name} -> {b.out}`)
	-- These are only useful on a Mac
	for _, d in w "usr/share usr/bin System/Library/Perl" do
		(sdk / d):remove()
	end
	sdk:move(b.out)
	lib.cc_facts(b.out, { ["include-dirs"] = { "usr/include" }, flags = FLAGS, cxxflags = {} })
end
