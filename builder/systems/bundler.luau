--!strict
-- Installs a Ruby application with Bundler from its Gemfile.lock (`bundler.deps`):
--     $out/lib/<name>/   application tree, with the gems in vendor/bundle
--     $out/bin/<exe>     stubs that load the application's own executable with that bundle
local core = require "../core"
local lists = require "../lists"
local strings = require "../strings"
local sys_libs = require "../sys_libs"
local types = require "../types"

type Build = types.Build
type Path = types.Path
type Options = { root: string, deps: string, without: { string }, test: { string }?, flags: { string } }

local bundler = {}

bundler.options = {
	without = { default = { "development", "test" }, doc = "Gemfile groups to leave out" },
	test = {
		type = "list",
		doc = "command run under `bundle exec` as the test (null: none, test gems are usually in `without`)",
	},
	flags = { default = {}, doc = "extra arguments for bundle install" },
}

function bundler.workdir(b: Build): Path
	return b.out / "lib" / b.spec.name
end

-- mkmf runs on the build machine's ruby but must describe the target, so the target's rbconfig.rb comes first
-- on RUBYLIB. It is copied, because its directory also has .so files that the build machine's ruby would load
local function use_target_rbconfig(b: Build)
	local ruby = core.dep_root(b, "ruby", "extensions compile against the target ruby")
	local target = ruby:glob("lib/ruby/*/*/rbconfig.rb")[1]
	assert(target, `no rbconfig.rb in {ruby}`)
	local dir = b.build / "cross-rbconfig"
	target:real():copy(dir / target.name)
	local others = b.env.RUBYLIB
	b.env.RUBYLIB = if others then `{dir}:{others}` else dir.text
end

-- Works in the final location. Bundler is configured through BUNDLE_* variables only, so there is no
-- .bundle/config to clean up
function bundler.setup(b: Build, o: Options)
	local app, env = b.cwd, b.env
	core.project_dir(b, o.root):copy(app)
	local vendor = (app / "vendor"):mkdir()
	b.run { "cp -rL ?/vendor/cache ?", o.deps, vendor / "cache" }
	vendor:make_writable();
	(b.path(o.deps) / "Gemfile.lock"):real():copy(app / "Gemfile.lock")
	env.BUNDLE_PATH = `{app}/vendor/bundle`
	env.BUNDLE_CACHE_PATH = `{app}/vendor/cache`
	env.BUNDLE_FROZEN = "true"
	env.BUNDLE_WITHOUT = table.concat(o.without, ":")
	env.BUNDLE_JOBS = tostring(b.njobs)
	env.BUNDLE_RETRY = "0"
	env.BUNDLE_USER_HOME = `{b.build}/bundle-home`
	env.GEM_HOME = `{b.build}/gem-home`
	env.MAKEFLAGS = `-j{b.njobs}`
	sys_libs.check(b, o.root)
	for name, value in sys_libs.env_for(b, "gems") do
		env[name] = value
	end
	-- BUNDLE_BUILD__<GEM> is the environment form of `bundle config build.<gem> <flags>`
	local gems: { string } = {}
	for gem, flags in sys_libs.gem_build_flags(b) do
		env[`BUNDLE_BUILD__{strings.replace(gem:upper(), "-", "___")}`] = flags
		table.insert(gems, gem)
	end
	if #gems > 0 then
		b.log("sys-libs", table.concat(gems, " "))
	end
	if b.platform.cross then
		use_target_rbconfig(b)
	end
end

function bundler.build(b: Build, o: Options)
	b.run { "bundle install --local --no-cache ?", o.flags }
	-- Extension logs and Makefiles contain the build directory. The archives and download cache are not needed
	-- at run time
	local vendor = b.cwd / "vendor"
	local ruby = vendor / "bundle/ruby"
	local junk = ruby:files { "*/extensions/**/{gem_make.out,mkmf.log}", "*/gems/*/ext/**/Makefile" }
	for _, p in lists.concat({ vendor / "cache" }, ruby:dirs "*/cache", junk) do
		p:remove()
	end
	core.fix_shebangs(b, vendor / "bundle")
end

function bundler.test(b: Build, o: Options)
	if o.test then
		b.run { "bundle exec ?", o.test }
	end
end

-- The stub finds the application relative to itself, so the output can be moved
local function bin_stub(b: Build, o: Options, name: string, ruby: Path): string
	local app = b.cwd
	local exe = if (app / "exe" / name):exists() then `exe/{name}` else `bin/{name}`
	assert((app / exe):exists(), `no exe/{name} or bin/{name} in {app}`)
	return table.concat({
		`#!{ruby}/bin/ruby`,
		`app = File.expand_path('../{app:from(b.out)}', __dir__)`,
		"ENV['BUNDLE_GEMFILE'] = \"#{app}/Gemfile\"",
		"ENV['BUNDLE_PATH'] = \"#{app}/vendor/bundle\"",
		`ENV['BUNDLE_WITHOUT'] = '{table.concat(o.without, ":")}'`,
		"ENV['BUNDLE_FROZEN'] = 'true'",
		"require 'bundler/setup'",
		`load "#\{app}/{exe}"`,
	}, "\n")
end

function bundler.install(b: Build, o: Options)
	local ruby = core.dep_root(b, "ruby", "the bin stubs run the target ruby")
	local bin = b.out / "bin"
	for _, name in b.spec.bin or {} do
		(bin / name):write(bin_stub(b, o, name, ruby));
		(bin / name):make_executable()
	end
end

return bundler
