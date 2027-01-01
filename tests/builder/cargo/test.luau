--!strict
local check = require "@builder/check"
local types = require "@builder/types"

return function(_: types.Build, t: check.Check)
	t.has_debug "bin/test-cargo"
end
