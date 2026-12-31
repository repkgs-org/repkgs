load("core.star", "dep_root", "edit")

# rbconfig.rb describes the build machine: configure's bash and clang's InstalledDir line
def rbconfig(c):
    for f in glob(c.out + "/lib/ruby/*/*/rbconfig.rb"):
        def change(text):
            shell = dep_root(c, "bash", "rbconfig SHELL") + "/bin/bash"
            text = re_sub('(CONFIG\\["SHELL"\\] = ")[^"]*', "${1}" + shell, text)
            return re_sub('(CONFIG\\["CC_VERSION_MESSAGE"\\] = "[^"]*?)\\\\nInstalledDir: [^"]*', "${1}", text)

        edit(f, change)
