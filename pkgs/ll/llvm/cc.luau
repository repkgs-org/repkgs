--!strict
-- Builds the `cc` package of a platform: a copy of the jig binary plus a config that names the sysroot. It is a
-- copy because jig finds etc/jig.json relative to /proc/self/exe
local lib = require "../../../bootstrap/lib"
local lists = require "../../../builder/lists"
local strings = require "../../../builder/strings"
local types = require "../../../builder/types"
local w = strings.words

type Path = types.Path

-- Absolute, because `cc` must work with an empty PATH, and `clang` on PATH is the caching one
local function llvm_bin(b: lib.Recipe, name: string): string
	return `{b.attrs.llvm}/bin/{name}`
end

local function lld(b: lib.Recipe): string
	return llvm_bin(b, lib.target_profile(b).lld)
end

-- Default flags for cc and additional ones for c++. An SDK brings its own in etc/cc/ (cc_facts in
-- bootstrap/lib.luau), with SYSROOT and LLD as placeholders. A libc we build gets the ELF defaults
local function driver_flags(b: lib.Recipe, sysroot: Path): ({ string }, { string })
	local given = lib.cc_fact(sysroot, "flags")
	if not given then
		local flags = lists.without(lib.ccflags(b), { "-unwindlib=none" })
		return lists.concat(flags, { "-unwindlib=libunwind", `--ld-path={lld(b)}` }), { "-stdlib=libc++" }
	end
	local function fill(flag: string): string
		return strings.replace(strings.replace(flag, "SYSROOT", sysroot), "LLD", lld(b))
	end
	return lists.concat(lib.target(b), lists.map(given, fill)), lists.map(lib.cc_fact(sysroot, "cxxflags") or {}, fill)
end

local STUB_LD = [[
SECTIONS {
  . = 0;
  .text : { KEEP(*(.text.header)) *(.text.entry) *(.text .text.* .rodata .rodata.*) }
  /DISCARD/ : { *(.dynsym .dynstr .hash .gnu.hash .dynamic .interp .comment .note.* .eh_frame*) }
}]]

-- crt_interp.o finds the interpreter relative to the binary. implant.luau needs the same code as a flat file
-- for `formatelf --set-entry-stub`
local function elf_policy(b: lib.Recipe)
	local dir, top = b.out / "lib", b.top
	-- Compile it by its bare name, or its file symbol would contain the store path
	b.path(b.attrs.crt_interp):copy(top / "crt_interp.c")
	local options = w [[
		-O2 -fPIE -ffreestanding -nostdlib -nostdinc -fno-builtin -fno-stack-protector -fno-asynchronous-unwind-tables
	]]
	local flags = lists.concat(lib.target(b), options)
	b.run { "clang ? -c crt_interp.c -o ?", flags, dir / "crt_interp.o" }
	b.run { "clang ? -DRELOC_STUB -fno-jump-tables -fvisibility=hidden -c crt_interp.c -o reloc_stub.o", flags }
	local layout = top / "stub.ld"
	layout:write(STUB_LD)
	b.run { "? -pie --no-dynamic-linker -e __reloc_start -T ? reloc_stub.o -o reloc_stub.elf", lld(b), layout }
	b.run { "llvm-objcopy -O binary -j .text reloc_stub.elf ?", dir / "reloc_stub.bin" }
end

local function script(file: Path, command: string)
	file:write(`#!/bin/sh\nexec {command} "$@"\n`)
	file:make_executable()
end

-- The programs only run when the target is the build machine
local function smoke_test(b: lib.Recipe)
	local exe, bin = lib.target_profile(b).exe, b.out / "bin"
	(b.top / "hello.c"):write [[
#include <stdio.h>
int main(void) { puts("cc ok"); }
]];
	(b.top / "hello.cc"):write [[
#include <print>
int main() { std::println("c++ ok"); }
]]
	b.run { "? hello.c -o hello?", bin / "cc", exe }
	b.run { "? -std=c++23 hello.cc -o hello++?", bin / "c++", exe }
	if b.attrs.runs then
		b.log("hello", `{b.output { "./hello" }} {b.output { "./hello++" }}`)
	end
end

return function(b: lib.Recipe)
	local a, out = b.attrs, b.out
	local sysroot = b.path(a.sysroot)
	local bin = (out / "bin"):mkdir();
	(out / "lib"):mkdir()
	local etc, include = (out / "etc"):mkdir(), (out / "include"):mkdir()
	local jig, reloc = b.path(a.prebuilt) / "bin/jig", b.path(a.reloc)

	-- All compiler names that build systems call. `clang` stays the plain compiler, because the bootstrap
	-- recipes call it directly
	jig:copy(bin / "jig")
	for _, n in w "cc c++ gcc g++ reloc-fixup gocacheprog rustcwrap" do
		(bin / n):link "jig"
	end
	-- lld picks its flavor from argv[0], and "ld" means ELF. Other targets need it spelled out
	local p = lib.target_profile(b)
	if p.ldFlavor then
		script(bin / "ld", `{llvm_bin(b, "lld")} -flavor {p.ldFlavor}`)
	elseif p.ldEmulation then
		script(bin / "ld", `{lld(b)} -m {p.ldEmulation}`)
	else
		(bin / "ld"):link(lld(b))
	end
	-- Build systems for mingw call these without a prefix, but they need to know the target
	if p.bfd then
		local windres = llvm_bin(b, "llvm-windres")
		script(bin / "windres", `{windres} --target={p.bfd} --preprocessor-arg=--sysroot={sysroot}`)
		script(bin / "dlltool", `{llvm_bin(b, "llvm-dlltool")} -m {p.dlltoolMachine}`)
	end
	-- CC_FOR_BUILD when cross compiling. A link is enough, because jig finds its config through /proc/self/exe
	if a.native then
		for _, n in { "cc", "c++" } do
			(bin / `{n}-build`):link(`{a.native}/bin/{n}`)
		end
	end

	-- The store directories that a depfile can mention. env.luau passes them to the compile cache as
	-- JIG_STORE_ROOTS
	local members = (sysroot / "roots"):read(); -- written by sysroot.luau
	(etc / "roots"):write(`{sysroot} {a.llvm} {members}`)

	-- reloc.h computes compiled-in directories relative to the binary. reloc_self.h is its part for one OS
	local header, own = reloc / "reloc.h", reloc / `reloc_self_{a.os}.h`
	header:copy(include / "reloc.h")
	own:copy(include / "reloc_self.h")

	-- The format is described in pkgs/ji/jig/src/driver.h. libtool asks `cc -print-prog-name=ld` whether the
	-- linker is GNU ld, and -B makes that return our bin/ld for this target instead of clang's ELF-only ld.lld
	local flags, cxxflags = driver_flags(b, sysroot)
	local conf: { { any } } = {
		{ "cc", llvm_bin(b, "clang") },
		{ "binfmt", a.binfmt },
		{ "flags", lists.concat({ `-B{bin}`, `-isystem{include}` }, flags) },
		{ "cxxflags", cxxflags },
		{ "prefix-map", { `{sysroot}=/sysroot`, `{out}=/cc` } },
	}
	if a.binfmt == "elf" then
		elf_policy(b)
		conf = lists.concat(
			conf,
			{
				{ "libc", sysroot.text },
				{ "interp", a.interp },
				{ "crt", `{out}/lib/crt_interp.o` },
				{ "runtimes", `{sysroot}/lib` },
			} :: { { any } }
		)
	end
	(etc / "jig.json"):write(b.json.encode(b.json.object(conf), 2))

	smoke_test(b)
end
