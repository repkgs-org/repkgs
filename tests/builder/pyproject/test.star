load("checks.star", "done", "expect")

def main():
    py = getenv("pkg") + "/bin/python3"
    out = sh_out('REPKGS_PROJECT=$src $py -c "import tproj; tproj.main()"', src = getenv("src"))
    expect("devEnv imports the project from REPKGS_PROJECT", out == "tproj-hello 1.0")
    expect("without it the project is not importable", not sh_ok('$py -c "import tproj"'))
    done()
