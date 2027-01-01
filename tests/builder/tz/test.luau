--!strict
-- libc must read the machine's time zones from /usr/share/zoneinfo, then /etc/zoneinfo (NixOS), never from its
-- own prefix (pkgs/gl/glibc/glibc-tzdir-etc-zoneinfo.patch). The sandbox has neither, so this checks the paths
-- compiled into libc, and does one lookup through TZDIR
local check = require "@builder/check"
local lists = require "@builder/lists"
local strings = require "@builder/strings"
local types = require "@builder/types"

return function(b: types.Build, t: check.Check)
	-- The sandbox only has the closure, so the only libc.so.6 in the store is the one that the binary uses
	local libc = b.path("/nix/store"):glob("*-sysroot-*/lib/libc.so.6")[1]
	t.ok("libc.so.6 is in the closure", libc ~= nil)
	local dirs = lists.filter(string.split(libc:read(), "\0"), function(text)
		return strings.has(text, "zoneinfo")
	end)
	table.sort(dirs)
	t.eq("zoneinfo directories are the system's", dirs, { "/etc/zoneinfo/%s", "/usr/share/zoneinfo" })
	local zone = b.output { t.pkg / "bin/tz", env = { TZDIR = `{t.fixtures}/zoneinfo`, TZ = "Test/Zone" } }
	t.eq("reads a zone file", zone, "TST")
end
