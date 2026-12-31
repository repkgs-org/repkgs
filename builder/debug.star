# The `debug` output: DWARF split off what was linked here. ELF by build-id, Mach-O as .dSYM by UUID
load("./core.star", "base", "is_elf", "is_macho", "note", "parent")

_OBJECT = "\\.(a|o|rlib)$"

def _grouped(rows, key):
    out = {}
    for r in rows:
        out.setdefault(getattr(r, key), []).append(r.file)
    return out.items()

def _size(debug):
    size = 0
    for e in walk(debug):
        size += e.size if e.kind == "file" else 0
    return size

# Moves the DWARF of every ELF jig linked here (marked by its package note) to `debug` under
# lib/debug/.build-id/, leaving .symtab and a .gnu_debuglink. Such a file with code but no
# DWARF means the build strips or drops -g: an error. Left alone: upstream binaries, copies
# from a dependency (already split), stubs whose .text is only crt glue (libpython3.so).
# `files`: those of the inventory (finish.star)
def split_debug(out, debug, njobs, files):
    strip_archives([f for f in files if re_find("\\.[ao]$", f.rel)])
    elfs = _elf_table([f.path for f in files if f.size > 3072 and not re_find(_OBJECT, f.rel)], njobs)
    stripped = [e.file.removeprefix(out + "/") for e in elfs if e.ours and not e.dwarf and not e.split and e.code]
    if stripped:
        fail("debug: linked here but no DWARF: %s. The build strips or drops -g. Fix that, or debug = false" % " ".join(stripped[:3]))
    foreign = [base(e.file) for e in elfs if not e.ours or e.split]
    if foreign:
        note("debug", "%d ELF files not linked here left as they are (%s…)" % (len(foreign), " ".join(foreign[:2])))
    ours = [e for e in elfs if e.ours and e.dwarf and not e.split]
    if not ours:
        return
    chmod("u+w", [e.file for e in ours])

    # one build-id twice is one binary installed twice: one .debug serves both
    def split(group):
        id, copies = group
        if not id:
            fail("debug: %s has no build-id" % copies[0])
        dbg = "%s/lib/debug/.build-id/%s/%s.debug" % (debug, id[:2], id[2:])
        mkdir(parent(dbg))
        sh_out("llvm-objcopy --only-keep-debug $f $dbg", f = copies[0])
        for f in copies:
            sh_out("llvm-objcopy --strip-debug --add-gnu-debuglink=$dbg $f")

    groups = _grouped(ours, "id")
    par(split, groups, jobs = njobs)
    note("debug", "%d files, %d bytes" % (len(groups), _size(debug)))

# objcopy fails on archives with non-object members (LTO bitcode, lib.rmeta): those keep DWARF
def strip_archives(archives):
    if not archives:
        return
    chmod("u+w", [f.path for f in archives])
    for f in archives:
        if not sh_ok("llvm-objcopy --strip-debug $f", f = f.path):
            note("debug", "DWARF left in " + f.rel)

# build-id, .debug_info and .gnu_debuglink presence per ELF, readelf batched and split at its "File:" headers
def _elf_table(candidates, njobs):
    elfs = [f for f in candidates if is_elf(f)]

    def one(text):
        id = re_find("Build ID: ([0-9a-f]+)", text)
        code = re_find("\\] \\.text\\s+PROGBITS\\s+[0-9a-f]+ [0-9a-f]+ ([0-9a-f]+)", text)
        return struct(
            file = text.split("\n", 1)[0],
            id = id[1] if id else None,
            # 0xcafe1a7e: the FDO package note jig links in
            ours = "0xcafe1a7e" in text,
            dwarf = ".debug_info" in text,
            split = ".gnu_debuglink" in text,
            # under 0x100: crt glue only, which has no DWARF on some cpus
            code = int(code[1] if code else "0", 16) >= 0x100,
        )

    def batch(files):
        text = sh_out("llvm-readelf -S -n $files")
        if len(files) == 1:
            return [one(files[0] + "\n" + text)]
        return [one(t) for t in ("\n" + text).split("\nFile: ")[1:]]

    chunks = [elfs[i:i + 64] for i in range(0, len(elfs), 64)]
    return [e for rows in par(batch, chunks, jobs = njobs) for e in rows]

# Mach-O: DWARF stays in the .o files, the binary has a debug map (N_OSO) naming them. dsymutil
# links it into lib/debug/<UUID>.dSYM while they exist. The map names /build and is stripped
def split_debug_macho(debug, njobs, files):
    strip_archives([f for f in files if re_find("\\.[ao]$", f.rel)])

    def uuid(f):
        # llvm-nm may fail: a java class starts with the magic of a fat Mach-O
        if " OSO " not in sh_result("llvm-nm -ap $f").out:
            return None
        m = re_find("uuid ([0-9A-F-]+)", sh_out("llvm-objdump --macho --private-headers $f"))
        return struct(file = f, uuid = m[1]) if m else None

    machos = [f.path for f in files if f.size > 3072 and not re_find(_OBJECT, f.rel) and is_macho(f.path)]
    ours = [r for r in par(uuid, machos, jobs = njobs) if r]
    if not ours:
        return
    chmod("u+w", [r.file for r in ours])

    def split(group):
        id, copies = group
        dsym = "%s/lib/debug/%s.dSYM" % (debug, id)

        # Relocations names the binary by absolute path
        sh("dsymutil $f -o $dsym", f = copies[0])
        rm("-rf", dsym + "/Contents/Resources/Relocations")
        for f in copies:
            sh_out("llvm-strip -S $f")

    groups = _grouped(ours, "uuid")
    par(split, groups, jobs = njobs)
    note("debug", "%d files, %d bytes" % (len(groups), _size(debug)))
