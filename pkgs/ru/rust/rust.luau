--!strict
-- Builds rust with x.py. The std_* phases build the rust-std package
local cargo = require "@builder/systems/cargo"
local core = require "@builder/core"
local lists = require "@builder/lists"
local sys_libs = require "@builder/sys_libs"
local strings = require "@builder/strings"
local types = require "@builder/types"

local w = strings.words

type Build = types.Build

local rust = {}

-- Their std needs no libc or linker, so we ship it with the compiler
local FREESTANDING = w "wasm32-unknown-unknown wasm32v1-none bpfel-unknown-none bpfeb-unknown-none"

-- fix_shebangs changed some vendored scripts, so drop the checksums of single files but keep those of the
-- crates
local function vendor_checksums(b: Build)
	for _, f in b.src:glob "vendor/*/.cargo-checksum.json" do
		local checksums = b.json.read(f)
		checksums.files = b.json.object {}
		f:write(b.json.encode(checksums))
	end
end

-- When cross compiling, llvm's bin/llvm-config is a target binary. host/llvm-config runs on the build machine
local function llvm_config(b: Build): string
	local root = core.dep_root(b, "llvm22", "libLLVM")
	return if b.platform.cross then `{root}/host/llvm-config` else `{root}/bin/llvm-config`
end

-- rustc's tables of cpu features match the LLVM in its source. With another major it rejects some features and
-- names others that do not exist
local function check_llvm(b: Build)
	local version = (b.src / "src/llvm-project/cmake/Modules/LLVMVersion.cmake"):read()
	local bundled = version:match "LLVM_VERSION_MAJOR (%d+)"
	local linked = b.output { llvm_config(b), "--version" }
	assert(
		bundled and strings.starts(linked, `{bundled}.`),
		`rust bundles LLVM {bundled} but links {linked}. Change llvm22 in package.nix and rust.luau of rust`
	)
end

local function linking(b: Build, cc: string, cxx: string, ar: string): { [string]: any }
	return { cc = b.tool(cc).text, cxx = b.tool(cxx).text, linker = b.tool(cc).text, ar = b.tool(ar).text }
end

-- Settings shared by rust and rust-std. The rustc and cargo on PATH are stage0
local function base_config(b: Build): any
	local host, stage0 = cargo.host_triple(b), b.tool("rustc").parent
	local target: { [string]: any } = {}
	if b.platform.cross then
		-- Build scripts and stage tools for the build machine need its cc
		target[host] = linking(b, b.env.CC_FOR_BUILD, b.env.CXX_FOR_BUILD, "llvm-ar")
	end
	return {
		["change-id"] = "ignore",
		profile = "dist",
		build = {
			build = host,
			rustc = `{stage0}/rustc`,
			cargo = `{stage0}/cargo`,
			docs = false,
			vendor = true,
			["locked-deps"] = true,
			["build-dir"] = b.build.text,
			jobs = b.njobs,
			["optimized-compiler-builtins"] = false,
		},
		install = { prefix = b.out.text, sysconfdir = "etc" },
		rust = {
			channel = "stable",
			["remap-debuginfo"] = true,
			["frame-pointers"] = true,
			lld = false,
			["llvm-tools"] = false,
		},
		llvm = { ["download-ci-llvm"] = false },
		target = target,
		dist = { ["compression-formats"] = { "gz" }, ["src-tarball"] = false },
	}
end

function rust.configure(b: Build)
	check_llvm(b)
	-- x.py runs cargo itself, so cargo.luau does not check [pin] sys for us. Without this check, a crate that
	-- links an unlisted library would only fail on Windows, in the import check
	sys_libs.check(b, ".")
	-- pkg-config-rs refuses to run with --target unless this is set
	b.env.PKG_CONFIG_ALLOW_CROSS = "1"
	for name, value in sys_libs.env_for(b, "cargo") do
		b.env[name] = value
	end
	vendor_checksums(b)

	local config, triple = base_config(b), b.platform.rustTriple
	config.build.host = { triple }
	config.build.target = lists.concat({ triple }, FREESTANDING)
	config.build.extended = true
	config.build.tools = w "cargo clippy rustfmt rustdoc rust-analyzer-proc-macro-srv"
	config.build.description = "repkgs" -- shown by `rustc --version`

	config.llvm["link-shared"] = true
	config.llvm["use-libcxx"] = true -- otherwise rustc_llvm links -lstdc++, and we only have libc++

	-- The dist profile only has line tables for std. 1 adds them for the compiler and tools, while 2 (full
	-- DWARF) would take gigabytes
	config.rust["debuginfo-level"] = if b.spec.debug then 1 else 0
	config.rust["llvm-bitcode-linker"] = false
	config.rust["codegen-backends"] = { "llvm" }
	config.rust["codegen-tests"] = false -- they need FileCheck, which our llvm does not install

	if b.platform.cross then
		-- The stage1 rustc runs on the build machine and links its libLLVM
		config.target[config.build.build]["llvm-config"] = `{core.tool_root(b, "llvm22")}/bin/llvm-config`
	end
	local ours = linking(b, "cc", "c++", "ar")
	ours.ranlib = b.tool("ranlib").text
	ours["crt-static"] = false
	ours["llvm-config"] = llvm_config(b)
	config.target[triple] = ours
	-- Optimized builtins for wasm need a wasm C toolchain (rust#132802)
	for _, freestanding in FREESTANDING do
		config.target[freestanding] = { ["optimized-compiler-builtins"] = false, profiler = false }
	end

	-- It would copy gcc-ld and libunwind.dll next to rustc.exe, but the launcher already finds the DLL
	config.dist["include-mingw-linker"] = false
	(b.src / "bootstrap.toml"):write(b.toml.encode(config))
end

function rust.build(b: Build)
	b.run { "python3 x.py build --stage 2", cwd = b.src }
end

function rust.install(b: Build)
	b.run { "python3 x.py install", cwd = b.src }
	-- Files of rust-installer. install.log contains a timestamp
	local junk = "lib/rustlib/{install.log,uninstall.sh,manifest-*,components,rust-installer-version}"
	for _, f in b.out:glob(junk) do
		f:remove()
	end
end

-- The installed rust is stage0 and only builds std for the target
function rust.std_configure(b: Build)
	vendor_checksums(b)
	local config, triple = base_config(b), b.platform.rustTriple
	config.build.host = {}
	config.build.target = { triple }
	config.build["local-rebuild"] = true
	config.rust["debuginfo-level-std"] = if b.spec.debug then 1 else 0
	local ours = linking(b, "cc", "c++", "llvm-ar")
	ours.ranlib = b.tool("llvm-ranlib").text
	ours["crt-static"] = false
	config.target[triple] = ours;
	(b.src / "bootstrap.toml"):write(b.toml.encode(config))
end

function rust.std_build(b: Build)
	b.run { "python3 x.py build --stage 0 library", cwd = b.src }
end

function rust.std_install(b: Build)
	-- x.py cannot install stage 0. It also only recognizes cargo's old target/deps layout, so with the current
	-- one its sysroot has nothing but self-contained/. Take that, and copy the hashed rlibs and their .rmeta
	-- files from cargo's new location
	local host, triple = cargo.host_triple(b), b.platform.rustTriple
	local built = b.build / host
	local rel = `lib/rustlib/{triple}/lib`
	local lib = b.out / rel;
	(built / "stage0-sysroot" / rel):copy(lib)
	for _, f in (built / "stage0-std" / triple):glob "dist/build/*/*/out/*.{rlib,rmeta,so}" do
		f:copy(lib / f.name)
	end
	-- In a native build x.py builds nothing here, and the copied sysroot is already complete
	assert(#lib:glob "*.rlib" > 0, `rust.std_install: no {triple} rlibs`)
end

return rust
