def _add(c, line):
    f = c.out + "/share/seen"
    write(f, read(f) + line + "\n")

# called from shell text, with a flag after --
def note(c, src, *words):
    _add(c, "%s %s" % (src == c.src, list(words)))

def set_spec(c):
    c.set_spec("version", "2")
    setenv(FROM_MODULE = "x")
    cd("/")

def see_spec(c):
    _add(c, "%s %s %s" % (c.spec["version"], getenv("FROM_MODULE"), getenv("PWD") == c.src))
