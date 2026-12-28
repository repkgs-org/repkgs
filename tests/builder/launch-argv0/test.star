# The launcher finds its record from the file the kernel ran (AT_EXECFN) when argv[0] is a bare
# name: a program that execs a helper by its full path but names it by its basename (gnupg starts
# gpg-agent so) must not depend on PATH. argv[0] reaches the program unchanged
load("checks.star", "done", "expect")

pkg = getenv("pkg")
hello = pkg + "/bin/hello"
exec_as = pkg + "/libexec/exec-as"

def run_as(file, argv0, path = ""):
    r = sh_result("PATH=$path $exec_as $file $argv0")
    expect("%s as %s runs: %s%s" % (file, argv0, r.out, r.err), r.code == 0)
    return r.out.strip()

def test():
    expect("bin/hello is a launcher", stat(hello).kind == "link" and exists(pkg + "/bin/.hello.launch"))

    # not on PATH, by its full path and from a relative one
    expect("full path, bare argv[0]", run_as(hello, "hello") == "hello hello")
    cd(pkg)
    expect("relative path, bare argv[0]", run_as("bin/hello", "hello") == "hello hello")
    cd("/")

    # PATH names another program of that name first: the file that ran still wins
    decoy = getenv("TMPDIR", "/tmp") + "/decoy"
    mkdir(decoy)
    write(decoy + "/hello", "#!/bin/sh\necho decoy\n")
    chmod("+x", decoy + "/hello")
    expect("a decoy on PATH is not taken", run_as(hello, "hello", path = decoy) == "hello hello")

    # the usual case: found on PATH by name
    r = sh_result("PATH=$pkg/bin:$PATH hello")
    expect("found on PATH: %s%s" % (r.out, r.err), r.code == 0 and r.out.startswith("hello "))

    # a path in argv[0] is still what selects the record
    expect("argv[0] with a slash", run_as(hello, hello) == "hello " + hello)
    print("launch-argv0: bare argv[0] found through AT_EXECFN, PATH lookup and path argv[0] kept")

test()
done()
