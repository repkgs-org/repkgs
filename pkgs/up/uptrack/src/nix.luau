--!strict
-- The package tree and wrappers for the nix commands
local strings = require "../../../../builder/strings"
local types = require "../../../../builder/types"

type Build = types.Build
type Path = types.Path

local nix = {}

-- $UPTRACK_ROOT defaults to the working directory
function nix.root(b: Build): Path
	return b.path(b.env.UPTRACK_ROOT or b.cwd.text)
end

function nix.tail(text: string, count: number): string
	local lines = strings.gsub(text, "\n+$", ""):split "\n"
	return table.concat(lines, "\n", math.max(1, #lines - count + 1))
end

-- Shows only the last `lines` lines of stderr (default: 3) when the program fails
function nix.output(b: Build, what: string, program: types.Program, lines: number?): string
	local r = b.try(program)
	if r.code ~= 0 then
		error(`{what}: {nix.tail(r.err, lines or 3)}`, 0)
	end
	return strings.gsub(r.out, "\n+$", "")
end

function nix.build(b: Build, attr: string): string
	local program: types.Program = { "nix-build ? -A ? --no-out-link", nix.root(b), attr }
	return strings.words(nix.output(b, `nix-build {attr}`, program, 40))[1]
end

-- Returns the sha256 of each file as SRI hash
function nix.prefetch(b: Build, urls: { string }): { string }
	return b.par(urls, function(url: string): string
		return b.json.decode(b.output { "nix store prefetch-file --json --hash-type sha256 ?", url }).hash
	end, 8)
end

-- Converts sha256 hashes from hex to SRI
function nix.sri(b: Build, hex: { string }): { string }
	if #hex == 0 then
		return {}
	end
	local program: types.Program = { "nix hash convert --hash-algo sha256 --to sri ?", hex }
	return strings.words(nix.output(b, "nix hash convert", program))
end

return nix
