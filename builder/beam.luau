--!strict
local core = require "./core"
local types = require "./types"

type Build = types.Build
type Path = types.Path

local beam = {}

-- Unpacks contents.tar.gz from a Hex tarball into `dest`
function beam.unpack(b: Build, tar: Path, dest: Path)
	dest:mkdir()
	b.run { "bsdtar -xOf ? contents.tar.gz | bsdtar -xzf - -C ?", tar, dest }
end

-- escript derives the module to call from its file name, so it cannot be renamed to bin/.<name> behind a
-- launcher. It keeps its name in lib/escript/
function beam.install_escript(b: Build, file: Path)
	local installed = b.out / "lib/escript" / file.name
	file:real():copy(installed)
	-- Use the target's escript from the dependencies, not the build machine's on PATH
	local escript = core.dep_root(b, "erlang", "escripts run under the target erlang") / "bin/escript"
	core.write_launcher(b, file.name, escript, { installed })
end

return beam
