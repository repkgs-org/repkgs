--!strict
-- Builds the layout that `clang --sysroot` and `-isysroot` expect: {usr/,}include, {usr/,}lib{,64}, and
-- compiler-rt as the resource dir in lib/clang. b.attrs.parts (libc, linux-headers, runtimes, an SDK) are
-- merged as links. Later parts win, because musl and the kernel both have include/scsi
local lib = require "./lib"

return function(b: lib.Recipe)
	local a, out = b.attrs, b.out;
	(out / "include"):mkdir();
	(out / "lib"):mkdir()
	for _, part in a.parts do
		b.run { "cp -rsf ?/. ?/", part, out }
	end
	b.run { "cp -rs ? ?", a.resource, out / "lib/clang" }
	-- MacOSX.sdk has a real usr/, and SDKSettings.json, which clang's darwin driver reads
	if not (out / "usr"):exists() then
		(out / "usr"):link "."
	end
	(out / "lib64"):link "lib"
	-- Copies instead of links, because some tools copy the output of `cc -print-file-name=crt*.o` as it is
	-- (rust's self-contained/)
	for _, o in out:glob "lib/*crt*.o" do
		local real = o:real()
		o:remove()
		real:copy(o)
	end
	-- Depfiles name the targets of the links, so the compile cache has to know them (JIG_STORE_ROOTS)
	(out / "roots"):write(`{table.concat(a.parts, " ")} {a.resource}\n`)
end
