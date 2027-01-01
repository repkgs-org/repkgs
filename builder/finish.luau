--!strict
-- Everything after the last phase: checks, debug split, launchers, relocation and the version check.
-- `finish.build` has the order
local core = require "./core"
local debug = require "./debug"
local exports = require "./exports"
local implant = require "./implant"
local launchers = require "./launchers"
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

local w, when = strings.words, lists.when
local insert = table.insert

type Build = types.Build
type Path = types.Path

-- `install` maps a destination under $out to one or more globs in the source tree. A destination ending in "/"
-- is a directory. `links` maps a path to its target, and entries in bin/ get the platform's exe suffix
local function install_map(b: Build)
	for dest, from in b.spec.install or {} do
		local globs = if type(from) == "string" then { from } else from
		local found: { Path } = {}
		for _, g in globs do
			found = lists.concat(found, b.src:glob(g, "any"))
		end
		assert(#found > 0, `install {dest}: nothing matches {table.concat(globs, " ")}`)
		local to = b.out / dest
		local within = strings.ends(dest, "/") or #found > 1
		for _, f in found do
			f:copy(if within then to / f.name else to)
		end
	end
	for path, target in b.spec.links or {} do
		local exe = if strings.starts(path, "bin/") then b.platform.ext.exe else ""
		local link = b.out / (path .. exe)
		link:link(target .. exe)
	end
end

-- Kept as a plain directory and not a tarball, because the store and binary caches compress and deduplicate
-- files. The store sets every mtime to 1, so make sees nothing to rebuild
local function save_tree(b: Build, tree: Path)
	for _, d in { "source", "build" } do
		(b.top / d):copy(tree / d)
	end
end

local function program(b: Build, root: Path, name: string): Path
	return root / "bin" / (name .. b.platform.ext.exe)
end

local function bins(b: Build, root: Path): { string }
	return b.spec.bin or if program(b, root, b.spec.name):exists() then { b.spec.name } else {}
end

local function check_layout(b: Build)
	assert(b.out:exists(), "nothing was installed into $out")
	for _, n in bins(b, b.out) do
		assert(program(b, b.out, n):exists(), `bin/{n}{b.platform.ext.exe} missing in output`)
	end
	for _, d in { "lib64", "sbin" } do
		assert(not (b.out / d):exists(), `{d}/ in output: install into lib/ and bin/`)
	end
	local precompiled = b.out:files("*.[pg]ch")[1]
	if precompiled then
		error(`precompiled headers in output do not relocate: {precompiled.rel}`, 0)
	end
end

-- Removes docs and files with absolute paths or timestamps. `clang -g a.c -o x` leaves an x.dSYM on Darwin, but
-- debug.split_macho creates its own
local function prune(b: Build)
	for _, d in w "share/doc share/info share/gtk-doc" do
		(b.out / d):remove()
	end
	for _, d in b.out:dirs "*.dSYM" do
		d:remove()
	end
	for _, f in b.out:files(w "*.la perllocal.pod .packlist lib/charset.alias") do
		f:remove()
	end
	for _, f in b.out:files "share/man/**.gz" do
		b.run { "gzip -d ?", f }
	end
end

local function prepare_binaries(b: Build)
	local format = b.platform.binfmt
	if format == "elf" then
		if b.spec.debug then
			debug.split(b)
		end
		-- `true` implants interpreter and stub. "ldso" leaves the file untouched behind a launcher
		if b.spec.prebuilt == true then
			implant(b)
		end
		launchers(b)
	elseif format == "macho" then
		if b.spec.debug then
			debug.split_macho(b)
		end
	else
		-- There is no debug output for PE yet. Static libraries are stripped anyway, because CodeView
		-- LF_BUILDINFO contains the compiler's store path
		debug.strip_archives(b, w "*.lib *.obj *.a")
		launchers(b)
	end
end

local function relocate(b: Build)
	prepare_binaries(b)
	-- Cross outputs must not refer to build machine packages
	local deny: { string } = {}
	if b.platform.cross then
		for _, d in lists.without(b.build_dependencies, b.dependencies) do
			deny = lists.concat(deny, { "--deny", d.text })
		end
	end
	if b.spec.prebuilt ~= "ldso" then
		-- System dylibs must exist in the SDK
		local sdk = when(b.platform.binfmt == "macho", "--sdk", b.platform.sysroot)
		b.run { "reloc-fixup ? --dest ? ? ?", b.out, b.dest, sdk, deny }
	end
end

-- Replaces the prefix with a path relative to the directory in `var`, for example ${pcfiledir}/../..
local function relative_text(b: Build, glob: string, var: string)
	for _, f in b.out:naming(b.out, glob) do
		f:replace(b.out, `$\{{var}}/{b.out:from(f.parent)}`)
	end
end

-- Makes foo-config and other sh scripts derive their prefix from $0
local function relative_scripts(b: Build)
	local own = `prefix={b.out}`
	for _, f in b.out:naming(b.out, "bin/*") do
		local found = false
		local lines = lists.map(f:lines(), function(line: string)
			if strings.gsub(line, "[\"']", "") == own then
				found = true
				return 'prefix=$(cd "$(dirname "$0")/.." && pwd -P)'
			end
			return strings.replace(line, b.out, "${prefix}")
		end)
		if found and string.match(lines[1], "^#!.*sh$") then
			f:write(table.concat(lines, "\n"))
			b.log("script", `{f.rel}: prefix from $0`)
		end
	end
end

-- Makes absolute links relative and fails on links that dangle or leave the store
local function relative_links(b: Build)
	for _, l in b.out:links() do
		-- Resolve from the final location in the store
		local dir = (b.dest / l.rel).parent
		local target = dir / l.target
		if target:within(b.out) then
			target = b.dest / target:from(b.out)
		end
		assert(target:within(b.store), `symlink {l.rel} -> {l.target} leaves the store`)
		if strings.starts(l.target, "/") then
			l:link(target:from(dir))
		end
		local now = if target:within(b.dest) then b.out / target:from(b.dest) else target
		assert(now.kind, `symlink {l.rel} -> {l.target} dangles`)
	end
end

-- Up to three strings that contain the prefix, to show in the error
local function lines_with_prefix(b: Build, f: Path): { string }
	local found: { string } = {}
	for text in string.gmatch(f:read(), "[\t\32-\126]+") do
		if strings.has(text, b.out.text) and not table.find(found, text) then
			insert(found, text)
			if #found == 3 then
				break
			end
		end
	end
	return lists.map(found, function(text: string)
		return string.sub(strings.replace(text, b.out, "$out"), 1, 120)
	end)
end

local function no_prefix_left(b: Build)
	local left = b.out:naming(b.out)
	if #left == 0 then
		return
	end
	local shown = lists.map(lists.slice(left, 1, 10), function(f: Path)
		return `  {f.rel}: {table.concat(lines_with_prefix(b, f), ", ")}`
	end)
	if #left > 10 then
		insert(shown, `  ... and {#left - 10} more`)
	end
	error(
		`not relocatable: {#left} files name the install prefix (shown as $out). Make the path relative to the `
			.. "file (reloc.h RELOC, ${pcfiledir}, $ORIGIN) or configure it away:\n"
			.. table.concat(shown, "\n"),
		0
	)
end

-- Removes the build prefix from all files, then moves the tree to the store
local function to_store(b: Build)
	b.out:make_writable()
	relative_text(b, "*.pc", "pcfiledir")
	relative_text(b, "*.cmake", "CMAKE_CURRENT_LIST_DIR")
	-- Man pages that quote the configured prefix have no relative form
	local pages = b.out:naming(b.out, "share/man/**")
	for _, f in pages do
		f:replace(b.out, "/usr")
	end
	if #pages > 0 then
		b.log("man", `{#pages} pages named the prefix, now /usr`)
	end
	relative_scripts(b)
	relative_links(b)
	no_prefix_left(b)
	-- Windows stores, and tar on a Windows runner, cannot hold symlinks. OpenSSL's 5600 man page aliases become
	-- copies
	if b.platform.os == "windows" then
		b.run { "cp -rL ? ?", b.out, b.dest }
		b.out:remove()
	else
		b.out:move(b.dest)
	end
end

-- `tests.version` is true for `--version`, or a string with the arguments. The string may start with one of our
-- programs, otherwise the first one is used. Returns nil when there is nothing to check
local function version_command(b: Build): { string }?
	local ours = bins(b, b.dest)
	local version = if b.spec.tests then b.spec.tests.version else nil
	if version == nil then
		version = #ours > 0
	end
	-- qemu-user does not follow launch's execve of the real binary, so cross builds need binfmt. wine works,
	-- because CreateProcess stays inside it
	local inside = b.platform.os == "windows" and #b.platform.emulator > 0
	if version == false or (b.platform.cross and not b.tests_run and not inside) then
		return nil
	end
	local words = if type(version) == "string" then version:split " " else { "--version" }
	return if table.find(ours, words[1]) then words else lists.concat({ ours[1] }, words)
end

-- An empty environment apart from HOME, which rebar3 needs, and the emulator's variables
local function bare_env(b: Build): { string }
	local env = {}
	for k, v in b.env do
		if strings.starts(k, "WINE") or strings.starts(k, "QEMU_") then
			insert(env, `{k}={v}`)
		end
	end
	table.sort(env)
	return lists.concat({ `HOME={b.top}` }, env)
end

-- dlaudit records failed dlopen calls. The audit libc needs surplus static TLS (for librustc_driver), which is
-- taken from every thread's stack. 64K is fine, because tokio workers have 2M
local function audit_env(b: Build, missed: Path): { string }
	if not b.platform.dlaudit then
		return {}
	end
	local env = {
		`LD_AUDIT={b.platform.dlaudit}`,
		`DLAUDIT_OUT={missed}`,
		"GLIBC_TUNABLES=glibc.rtld.optional_static_tls=0x10000",
	}
	if #b.platform.emulator == 0 then
		return env
	end
	local options: { string } = {} -- for qemu
	for _, var in env do
		options = lists.concat(options, { "-E", var })
	end
	return options
end

local function prints_version(b: Build, root: Path, command: { string }, want: string)
	local missed = b.top / "dlaudit.txt"
	missed:remove()
	local r = b.try {
		w "env -i",
		bare_env(b),
		b.platform.emulator,
		audit_env(b, missed),
		program(b, root, command[1]),
		lists.slice(command, 2),
		cwd = b.path "/",
	}

	local shown = table.concat(command, " ")
	if r.code ~= 0 or not strings.has(r.out .. r.err, want) then
		error(`version check: "{shown}" did not print {want} (exit {r.code})\n{r.out}{r.err}`, 0)
	end
	local optional = if b.spec.tests then b.spec.tests.dlopen else nil
	local names = if missed:exists() then lists.unique(strings.words(missed:read())) else {}
	names = lists.without(names, optional or {})
	if #names > 0 then
		error(
			`version check: "{shown}" dlopens {table.concat(names, ", ")}, not in the closure (a missing dependency, `
				.. "or tests.dlopen = [names] if optional)",
			0
		)
	end
end

-- Store paths needed next to the relocated copy: everything the build saw, launch (the target of bin/ links)
-- and the transitive DLL directories in PE launch records. ELF files reach the latter through the real store
local function closure_roots(b: Build): { Path }
	local roots = table.clone(b.roots)
	if b.platform.launch then
		insert(roots, b.platform.launch.parent.parent)
	end
	for _, dir in exports.of(b, b.dest).dllDirs or {} do
		local top = string.split(b.path(dir):from(b.store), "/")[1]
		insert(roots, b.store / top)
	end
	return lists.unique(roots)
end

-- Runs in place and again from a copy of the closure under another root, to prove that the output relocates
local function version_check(b: Build)
	local command = version_command(b)
	if not command then
		return
	end
	local want = strings.gsub(b.spec.version, "%-r%d+$", "")
	prints_version(b, b.dest, command, want)
	local root = (b.top / "relocated"):mkdir()
	for _, d in closure_roots(b) do
		(root / d.name):link(d)
	end
	b.dest:copy(root / b.dest.name)
	prints_version(b, root / b.dest.name, command, want)
	root:remove()
	b.log("version", `{table.concat(command, " ")} -> {want}`)
end

type Counted = { value: string, count: number }

-- In order of first appearance
local function counted(values: { string }): { Counted }
	return lists.map(lists.group(values, tostring), function(g): Counted
		return { value = g.key, count = #(g.items :: { string }) }
	end)
end

type Run = { tool: string, outcome: string, subject: string }

-- The subject of a miss ends in the reason, for example "<source> new-key" or "<source> inputs-changed:<path>"
local function log_misses(b: Build, tool: string, runs: { Run })
	local kinds: { string }, stale: { string } = {}, {}
	for _, r in runs do
		local reason = r.subject:match " ([^ ]*)$"
		if reason and strings.starts(r.outcome, "compiled") then
			local kind, path = reason:match "^([^:]*):?(.*)$"
			insert(kinds, kind :: string)
			if strings.starts(reason, "inputs-changed:") then
				insert(stale, path :: string)
			end
		end
	end
	if #kinds > 0 then
		local shown = lists.map(counted(kinds), function(c: Counted)
			return `{c.value}={c.count}`
		end)
		b.log(`{tool}-misses`, table.concat(shown, " "))
	end
	if #stale > 0 then
		local paths = counted(stale)
		table.sort(paths, function(x: Counted, y: Counted)
			return if x.count == y.count then x.value < y.value else x.count > y.count
		end)
		local shown = lists.map(paths, function(c: Counted)
			return `{c.value} ×{c.count}`
		end)
		b.log(`{tool}-stale`, table.concat(shown, ", ", 1, math.min(5, #shown)))
	end
end

-- Logs "jig: cc cached=812/855 (95%) compiled=40 …" from $JIG_LOG. Its lines are tool, outcome, subject and
-- milliseconds, separated by tabs
local function cache_summary(b: Build)
	local log, uncached = b.top / "jig.log", b.top / "jig-uncached.log"
	if not log:exists() then
		return
	end
	local runs: { Run } = {}
	for _, line in log:lines() do
		local cells = line:split "\t"
		-- `query` (cc -v, -dM, -print-*) is not a build step
		if cells[2] ~= "query" then
			insert(runs, { tool = cells[1], outcome = cells[2] or "", subject = cells[3] or "" })
		end
	end
	local tools = lists.group(runs, function(r: Run)
		return r.tool
	end)
	local parts = lists.map(tools, function(t)
		local outcomes = lists.map(t.items, function(r: Run)
			return r.outcome
		end)
		local cached, rest = 0, ""
		for _, c in counted(outcomes) do
			if c.value == "cached" then
				cached = c.count
			else
				rest ..= ` {c.value}={c.count}`
			end
		end
		return `{t.key} cached={cached}/{#t.items} ({cached * 100 // #t.items}%){rest}`
	end)
	if #parts > 0 then
		b.log("jig", table.concat(parts, ", "))
	end
	for _, t in tools do
		log_misses(b, t.key, t.items)
	end
	-- Log a random sample of calls that jig cannot cache
	local lines = if uncached:exists() then uncached:lines() else {}
	for _ = 1, math.min(5, #lines) do
		b.log("uncached", string.sub(table.remove(lines, math.random(#lines)) :: string, 1, 300))
	end
end

local finish = {}

-- `tree` receives the source and build tree when tests.separate is set
function finish.build(b: Build, tree: Path?)
	install_map(b)
	if tree then
		save_tree(b, tree)
	end
	check_layout(b)
	b.out:make_writable() -- some files are installed with mode 0111 (sudo), but the next steps must read them
	prune(b)
	-- prepare.luau put the build's interpreters into source scripts, and some of those were installed
	core.undo_shebangs(b, b.out)
	b.debug:mkdir()
	relocate(b)
	exports.write(b)
	to_store(b)
	version_check(b)
	cache_summary(b)
end

-- The tests derivation only produces a marker file. Its `b.out` is the package that was tested
function finish.tests(b: Build)
	local result = b.json.record({ package = b.out.text, passed = true }, { "package", "passed" });
	(b.dest / "result.json"):write(b.json.encode(result, 2))
	b.log("tests", "passed")
end

return finish
