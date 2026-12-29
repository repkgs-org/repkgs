# Rows (dicts with the same keys) as columns with two spaces between them, with a head line

def table(rows):
    keys = list({k: None for r in rows for k in r})
    cells = [keys] + [[str(r.get(k, "")) for k in keys] for r in rows]
    widths = [max([len(line[i]) for line in cells]) for i in range(len(keys))]
    lines = ["  ".join([c + " " * (w - len(c)) for c, w in zip(line, widths)]).rstrip() for line in cells]
    return "\n".join(lines)
