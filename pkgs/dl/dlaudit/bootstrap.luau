--!strict
-- Builds dlaudit.so, the LD_AUDIT module that makes finish.luau's version check fail when a dlopen finds
-- nothing. It may only depend on libc, because it is loaded into the audited process. So it uses header-only
-- C++ and -nostdlib++
local lib = require "../../../bootstrap/lib"

return function(b: lib.Recipe)
	local dir = (b.out / "lib"):mkdir()
	b.run {
		"c++ -std=c++23 -O2 -Wall -Wextra -Werror -fno-exceptions -fno-rtti -shared -fPIC -nostdlib++ -o ? ?",
		dir / "dlaudit.so",
		b.attrs.dlaudit,
	}
end
