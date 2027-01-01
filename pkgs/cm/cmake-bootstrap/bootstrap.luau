--!strict
-- Builds cmake with its own ./bootstrap, only to configure LLVM in pkgs/ll/llvm/toolchain.luau
local lib = require "../../../bootstrap/lib"
local strings = require "../../../builder/strings"
local w = strings.words

return function(b: lib.Recipe)
	local src = lib.unpack(b, "cmake")
	local sh = b.tool "sh"
	b.cwd = (b.top / "build"):mkdir()
	-- stylua: ignore
	b.run {
		sh, src / "bootstrap", `--prefix={b.out}`, `--parallel={b.njobs}`, w "--no-system-libs --no-qt-gui --",
		w "-DCMAKE_USE_OPENSSL=OFF -DBUILD_TESTING=OFF -DBUILD_CursesDialog=OFF -DCMake_BUILD_LTO=OFF",
		`-DCMAKE_SYSTEM_PREFIX_PATH={b.attrs.sysroot}`,
		env = { CC = "cc", CXX = "c++", MAKE = b.tool "make", CONFIG_SHELL = sh },
	}
	b.run { "make -j ? SHELL=?", b.njobs, sh }
	b.run { "make install SHELL=?", sh };
	(b.out / "doc"):remove()
	for _, d in b.out:glob("share/cmake-*/Help", "any") do
		d:remove()
	end
end
