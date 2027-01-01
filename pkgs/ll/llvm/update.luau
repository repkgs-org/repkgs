--!strict
-- uptrack hook. Writes builtins-<platform>.txt, the compiler-rt sources that cmake would select for each
-- target. With these lists, compiler-rt.luau needs no cmake
local cli = require "../../../tools/cli"
local strings = require "../../../builder/strings"
local lists = require "../../../builder/lists"
local nix = require "../../up/uptrack/src/nix"
local pipeline = require "../../up/uptrack/src/pipeline"
local types = require "../../../builder/types"

local w = strings.words

type Build = types.Build
type Path = types.Path

-- Triples by the name of the list
local TARGETS: { [string]: string } = {
	x86_64 = "x86_64-unknown-linux-gnu",
	aarch64 = "aarch64-unknown-linux-gnu",
	riscv64 = "riscv64-unknown-linux-gnu",
	loongarch64 = "loongarch64-unknown-linux-gnu",
	powerpc64le = "powerpc64le-unknown-linux-gnu",
	["x86_64-windows-msvc"] = "x86_64-pc-windows-msvc",
	["x86_64-windows-gnu"] = "x86_64-w64-mingw32",
	["aarch64-windows-msvc"] = "aarch64-pc-windows-msvc",
}

-- compiler-rt's Apple build needs xcrun and PlistBuddy, so it cannot be configured here. It differs little from
-- the ELF list of the same cpu, so derive it (the `if(APPLE)` blocks in lib/builtins/CMakeLists.txt and
-- Darwin-excludes/osx.txt)
local APPLE_ADDS = w [[
	atomic_flag_clear.c atomic_flag_clear_explicit.c atomic_flag_test_and_set.c
	atomic_flag_test_and_set_explicit.c atomic_signal_fence.c atomic_thread_fence.c
]]
local function apple_sources(src: Path, linux: { string }): { string }
	local excludes = (src / "compiler-rt/lib/builtins/Darwin-excludes/osx.txt"):lines()
	return lists.sorted(lists.filter(lists.concat(linux, APPLE_ADDS), function(f: string): boolean
		local stem = strings.gsub(strings.basename(f), "%.[^.]*$", "")
		return f ~= "enable_execute_stack.c" and not table.find(excludes, stem)
	end))
end

local function in_shell(b: Build, what: string, command: { string }): string
	local tools = w "cmake ninja llvmPackages.clang-unwrapped llvmPackages.lld llvmPackages.llvm"
	local program: types.Program = { "nix-shell", "-p", tools, "--run", table.concat(command, " ") }
	return nix.output(b, what, program, 20)
end

-- Configures lib/builtins for one target and reads the sources from ninja's target list
local function builtins_sources(b: Build, src: Path, name: string, triple: string): { string }
	local system = if strings.has(name, "windows") then "Windows" else "Linux"
	local build = src / `build-{name}`
	in_shell(b, `cmake for {name}`, {
		"cmake",
		"-S",
		`{src}/compiler-rt/lib/builtins`,
		"-B",
		build.text,
		"-G Ninja",
		"-DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DCMAKE_ASM_COMPILER=clang",
		-- cmake's Windows-Clang platform needs an rc compiler, and all three languages must use the same target
		"-DCMAKE_RC_COMPILER=llvm-rc",
		`-DCMAKE_C_COMPILER_TARGET={triple} -DCMAKE_CXX_COMPILER_TARGET={triple}`,
		`-DCMAKE_ASM_COMPILER_TARGET={triple}`,
		"-DCMAKE_C_COMPILER_WORKS=ON -DCMAKE_CXX_COMPILER_WORKS=ON",
		`-DCMAKE_SYSTEM_NAME={system} -DCMAKE_SYSTEM_PROCESSOR={name:match "^[^-]*"}`,
		"-DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON -DCOMPILER_RT_BUILTINS_HIDE_SYMBOLS=ON",
		-- Same choices as in compiler-rt.luau. atomic.c is included because we have no libatomic.so. BAREMETAL
		-- leaves out the three files that need a hosted libc (emutls, enable_execute_stack, eprintf). crtbegin
		-- and crtend are built separately
		"-DCOMPILER_RT_EXCLUDE_ATOMIC_BUILTIN=OFF -DCOMPILER_RT_BAREMETAL_BUILD=ON -DCOMPILER_RT_BUILD_CRT=OFF",
	})
	-- Maps each object of clang_rt.builtins back to its source. aarch64's outline atomics are generated files,
	-- listed as "@lse/outline_atomic_<op><size>_<model>.S"
	local out: { string } = {}
	local targets = in_shell(b, `ninja for {name}`, { "ninja", "-C", build.text, "-t targets all" })
	for _, line in strings.lines(targets) do
		local object = line:match "^CMakeFiles/clang_rt%.builtins[^/:]*%.dir/([^:]*)%.o:"
			or line:match "^CMakeFiles/clang_rt%.builtins[^/:]*%.dir/([^:]*)%.obj:"
		if object then
			local lse = object:match "/(outline_atomic_[^/]*)$"
				or object:match "outline_atomic_helpers%.dir/.*/?([^/]+)$"
			table.insert(out, if lse then `@lse/{lse}` else object)
		end
	end
	assert(#out > 0, `{name}: ninja has no objects of clang_rt.builtins`)
	return lists.sorted(out)
end

local hook: pipeline.Hook = {
	files = function(b: Build, entry: pipeline.Package): { [string]: string }
		local url = ""
		for _, s in entry.sources or {} do
			url = if s.key == "default" then s.url else url
		end
		local fetched = nix.output(b, `prefetch {url}`, { "nix", "store", "prefetch-file", "--json", url })
		local members = w "--strip-components 1 --wildcards */compiler-rt */cmake"
		local found = cli.with_temp_dir(b, function(src): { [string]: { string } }
			b.run { "tar -xf ? -C ? ?", b.json.decode(fetched).storePath :: string, src, members }
			local found: { [string]: { string } } = {}
			for name, triple in TARGETS do
				found[name] = builtins_sources(b, src, name, triple)
			end
			found["aarch64-macos"] = apple_sources(src, found.aarch64)
			return found
		end)
		local files: { [string]: string } = {}
		for name, sources in found do
			b.log("", `  {name}: {#sources} builtins sources`)
			files[`builtins-{name}.txt`] = table.concat(sources, "\n") .. "\n"
		end
		return files
	end,
}

return hook
