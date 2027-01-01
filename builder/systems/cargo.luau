--!strict
-- Runs cargo offline against a vendored registry. rustc goes through jig's cache
local core = require "../core"
local exports = require "../exports"
local lists = require "../lists"
local sys_libs = require "../sys_libs"
local strings = require "../strings"
local types = require "../types"

local insert = table.insert
local when = lists.when

type Build = types.Build
type Path = types.Path
type Options = {
	root: string,
	deps: string?,
	features: { string },
	noDefaultFeatures: boolean,
	flags: { string },
	skipTests: { string },
	cratePatches: { [string]: { string } },
}

local cargo = {}

cargo.options = {
	features = { default = {}, doc = "--features" },
	noDefaultFeatures = { default = false, doc = "--no-default-features" },
	flags = { default = {}, doc = "extra arguments for cargo build and cargo test" },
	skipTests = { default = {}, doc = "cargo test --skip filters (substring of the test path)" },
	cratePatches = {
		default = {},
		type = "record",
		doc = "crate name -> patches applied to its vendored copy (-p1 inside the crate)",
	},
}

local function args(o: Options): { string }
	return lists.concat(
		when(o.noDefaultFeatures, "--no-default-features"),
		when(#o.features > 0, `--features={table.concat(o.features, ",")}`),
		o.flags
	)
end

-- Copies only the patched crates and links the others
local function patched_vendor(b: Build, deps: Path, patches: { [string]: { string } }): Path
	local vendor = (b.build / "vendor"):mkdir()
	local crates = lists.filter(deps:children(), function(c: Path)
		return c.name:sub(1, 1) ~= "."
	end)
	for _, c in crates do
		(vendor / c.name):link(c)
	end
	for crate, files in patches do
		local hits = lists.filter(crates, function(c: Path)
			return c.name:match "^(.+)%-%d[^-]*$" == crate
		end)
		assert(#hits > 0, `cargo.cratePatches: no vendored crate {crate}`)
		for _, c in hits do
			local copy = vendor / c.name
			copy:remove()
			c:copy(copy)
			for _, f in files do
				b.log("patch", `{c.name}: {f}`)
				b.run { "patch -d ? -p1 -F0 -i ?", copy, f }
			end
		end
	end
	return vendor
end

-- The toolchain only has std for the build machine. The target's std is a separate package, <toolchain>-std, so
-- this links both into one sysroot
local function cross_sysroot(b: Build, target: string): Path
	local sysroot = b.build / "rust-sysroot"
	local toolchain = b.tool("rustc").parent.parent
	local std = core.tool_root(b, `{exports.of(b, toolchain).name}-std`)
	local rustlib = (sysroot / "lib/rustlib"):mkdir()
	for _, d in (toolchain / "lib/rustlib"):children() do
		(rustlib / d.name):link(d)
	end
	(rustlib / target):link(std / "lib/rustlib" / target)
	return sysroot
end

local function config(b: Build, vendor: Path?, host: string, target: string): string
	-- Panic messages contain source paths, so remap everything that depends on the build. The flags go here
	-- because a RUSTFLAGS variable would override them. Frame pointers match the C flags
	local rustflags = { `--remap-path-prefix={b.src}=/src`, `--remap-path-prefix={b.env.CARGO_HOME}=/cargo` }
	-- An empty prefix would match every path
	if vendor then
		insert(rustflags, `--remap-path-prefix={vendor}=/vendor`)
	end
	insert(rustflags, "-Cforce-frame-pointers=yes")
	if b.platform.cross then
		insert(rustflags, `--sysroot={cross_sysroot(b, target)}`)
	end
	local config: { [string]: any } = {
		net = { offline = true },
		build = { jobs = b.njobs },
		target = { [target] = { linker = "cc", rustflags = rustflags } },
	}
	if host ~= target then
		config.target[host] = { linker = b.env.CC_FOR_BUILD, rustflags = rustflags }
	end
	if vendor then
		config.source = {
			["crates-io"] = { ["replace-with"] = "vendored" },
			vendored = { directory = vendor.text },
		}
	end
	return b.toml.encode(config)
end

function cargo.host_triple(b: Build): string
	local host = string.match(b.output "rustc -vV", "host: ([^\n]+)")
	return assert(host, "rustc -vV names no host")
end

-- Also used when another build system runs cargo, such as pyapp for Rust sdists. `vendor` is nil when the
-- source vendors its own crates
function cargo.configure_home(b: Build, vendor: Path?, home: Path)
	home:mkdir()
	local target = b.platform.rustTriple
	b.env.CARGO_HOME = home.text
	b.env.CARGO_TARGET_DIR = `{b.build}/target`
	b.env.RUSTC = b.tool("rustc").text
	local host = cargo.host_triple(b)
	b.env.CARGO_BUILD_TARGET = target
	-- pkg-config-rs, which most -sys crates use to find libraries, refuses to run with --target unless this is
	-- set
	b.env.PKG_CONFIG_ALLOW_CROSS = "1"
	local names: { string } = {}
	for name, value in sys_libs.env_for(b, "cargo") do
		b.env[name] = value
		insert(names, name)
	end
	if #names > 0 then
		b.log("sys-libs", table.concat(names, " "))
	end
	-- bindgen asks this clang for its include directories, so it must be our wrapper
	b.env.CLANG_PATH = b.tool("cc").text;
	(home / "config.toml"):write(config(b, vendor, host, target))
	b.env.RUSTFLAGS = nil :: any
end

function cargo.setup(b: Build, o: Options)
	local vendor = if o.deps then b.path(o.deps) else nil
	if next(o.cratePatches) then
		assert(vendor, "cargo.cratePatches: the source vendors its own crates")
		vendor = patched_vendor(b, vendor, o.cratePatches)
	end
	sys_libs.check(b, o.root)
	cargo.configure_home(b, vendor, b.build / "cargo-home")
end

function cargo.build(b: Build, o: Options)
	b.run { "cargo build --release --offline ?", args(o) }
end

function cargo.test(b: Build, o: Options)
	local skip: { string } = {}
	for _, s in o.skipTests do
		skip = lists.concat(skip, { "--skip", s })
	end
	b.run { "cargo test --release --offline ? -- --test-threads ? ?", args(o), core.test_jobs(b), skip }
end

function cargo.install(b: Build)
	-- cargo adds the triple to the path because CARGO_BUILD_TARGET is set
	local release = b.path(b.env.CARGO_TARGET_DIR) / b.env.CARGO_BUILD_TARGET / "release"
	local exe = b.platform.ext.exe
	local names: { string } = {}
	for _, f in release:children() do
		-- Skip cargo's own files (libraries, .d files, .cargo-lock). The rest are binaries
		local own = strings.starts(f.name, "lib") or strings.starts(f.name, ".")
		local suffix = f.name:match "%.(%w+)$"
		if f.kind ~= "file" or own or suffix == "d" or suffix == "rlib" or suffix == "pdb" then
			continue
		end
		local bin = strings.cut_end(f.name, exe)
		if not b.spec.bin or table.find(b.spec.bin, bin) then
			insert(names, f.name)
		end
	end
	core.install_bins(b, release, names)
end

return cargo
