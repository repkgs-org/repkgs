--!strict
-- Wraps the functions of host.cpp in the `Host` interface of types.luau
local lists = require "./lists"
local paths = require "./paths"
local programs = require "./programs"
local toml = require "./toml"
local types = require "./types"
local yaml = require "./yaml"

local function reader(path: (string) -> types.Path, decode: (string) -> any): (types.Text) -> any
	return function(file)
		local ok, value = pcall(decode, path(tostring(file)):read())
		return if ok then value else error(`{file}: {value}`, 0)
	end
end

local function json(raw: any, path: (string) -> types.Path): types.Json
	return {
		decode = raw.from_json,
		read = reader(path, raw.from_json),
		encode = raw.to_json,
		object = raw.object,
		record = function(value: any, fields: { string }): any
			local out = {}
			for _, k in fields do
				if value[k] ~= nil then
					table.insert(out, { k, value[k] } :: { any })
				end
			end
			return raw.object(out)
		end,
		pairs = function(object: any): { { any } }
			-- A plain {} used as a default has no key order
			if next(object) == nil and not getmetatable(object) then
				return {}
			end
			return lists.map(raw.keys(object), function(k: string): { any }
				return { k, object[k] }
			end)
		end,
	}
end

return function(raw: any): types.Host
	local path = paths.maker(raw)
	local separator = if raw.windows then ";" else ":"
	local b: types.Host = {
		env = raw.env(),
		cwd = path(raw.real_path "."),
		njobs = raw.cpus(),
		trace = true,
		path = path,
		join_paths = function(dirs: { any }): string
			return table.concat(lists.map(dirs, tostring), separator)
		end,
		split_paths = function(list: string): { string }
			return lists.filter(list:split(separator), function(dir: string)
				return dir ~= ""
			end)
		end,
		-- Nix's structured log format, so that `nix build` shows the current phase and `nix log` keeps the text
		log = function(kind: string, text: string)
			local event = if kind == "phase"
				then { { "action", "setPhase" }, { "phase", text } }
				else { { "action", "msg" }, { "level", 3 }, { "msg", `{kind}: {text}` } } :: any
			raw.log("@nix " .. raw.to_json(raw.object(event)))
		end,
		hash = raw.hash,
		load = raw.load,
		json = json(raw, path),
	} :: any
	local t = toml(b.json)
	b.toml = { decode = t.decode, encode = t.encode, read = reader(path, t.decode) }
	b.yaml = yaml(b.json)
	programs(raw, b)
	return b
end
