load("core.star", "dep_root", "edit", "tool")

def retarget(c):
    tools = [(tool(t), "%s/bin/%s" % (dep_root(c, t, "the scripts run it"), t)) for t in ["m4", "perl", "bash"]]

    def change(text):
        for old, new in tools:
            text = text.replace(old, new)
        return text

    for f in glob(c.out + "/bin/*"):
        edit(f, change)
