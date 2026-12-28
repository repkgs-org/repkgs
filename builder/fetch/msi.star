# Just enough of the Windows Installer table format, read from the streams `7zz x foo.msi`
# leaves behind (!_StringPool, !_StringData, !_Columns, !<Table>): tables are column-major,
# integers offset by 0x8000 / 0x80000000, strings are indexes into the pool.

# bytes are lists of numbers here
def read_bytes(file):
    return list(read(file).elem_ords())

def int_at(b, at, width):
    return sum([b[at + i] << (8 * i) for i in range(width)])

def sum(numbers):
    total = 0
    for n in numbers:
        total += n
    return total

# {strings, ref: the width of an index into them}. The pool has entries of 4 bytes: the length of a
# string and the number of its uses. A length of 0 with uses says that the next entry is the length
def string_pool(dir):
    pool = read_bytes(dir + "/!_StringPool")
    data = read(dir + "/!_StringData")
    strings = [None]
    offset = 0
    long = False
    for i in range(4, len(pool), 4):
        length = int_at(pool, i, 4 if long else 2)
        if not long and length == 0 and int_at(pool, i + 2, 2) != 0:
            long = True
            continue
        long = False
        strings.append(data[offset:offset + length])
        offset += length
    return struct(strings = strings, ref = 3 if int_at(pool, 0, 4) >= 0x80000000 else 2)

# kinds: "s" (string ref), 2 or 4 (integer bytes) per column
def rows(raw, kinds, pool):
    widths = [pool.ref if k == "s" else k for k in kinds]
    n = len(raw) // sum(widths)
    columns = []
    start = 0
    for kind, width in zip(kinds, widths):
        values = [int_at(raw, start + r * width, width) for r in range(n)]
        start += n * width
        if kind == "s":
            values = [pool.strings[v] if v < len(pool.strings) else None for v in values]
        else:
            values = [v - (0x8000 if width == 2 else 0x80000000) if v else None for v in values]
        columns.append(values)
    return zip(*columns)

# [{column: value}] of one table
def table(dir, name):
    pool = string_pool(dir)
    columns = []
    for of, _, column, type in rows(read_bytes(dir + "/!_Columns"), ["s", 2, "s", 2], pool):
        if of == name:
            columns.append((column, "s" if type & 0x800 else 2 if type & 0xff == 2 else 4))
    file = "%s/!%s" % (dir, name)
    if not columns or not exists(file):
        return []
    names = [column for column, _ in columns]
    return [dict(zip(names, r)) for r in rows(read_bytes(file), [kind for _, kind in columns], pool)]

def cabinets(dir):
    return [m["Cabinet"] for m in table(dir, "Media") if m["Cabinet"] != None]

# "short|long:source" -> "long"
def long_name(name):
    return name.split("|")[-1].split(":")[0]

# {<File id, the cabinet member name>: <install path>}
def install_paths(dir):
    dirs = {d["Directory"]: d for d in table(dir, "Directory")}
    component_dir = {c["Component"]: c["Directory_"] for c in table(dir, "Component")}

    def parent(id):
        above = dirs[id]["Directory_Parent"]
        return [above] if above in dirs else []

    paths = {}
    for id in set(component_dir.values()):
        names = [long_name(dirs[d]["DefaultDir"]) for d in closure([id] if id in dirs else [], parent)]
        paths[id] = [n for n in reversed(names) if n not in (".", "SourceDir")]
    return {
        f["File"]: "/".join(paths[component_dir[f["Component_"]]] + [long_name(f["FileName"])])
        for f in table(dir, "File")
    }
