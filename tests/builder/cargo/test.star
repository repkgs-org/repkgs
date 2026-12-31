load("checks.star", "done", "has_debug")

def main():
    has_debug("bin/test-cargo")
    done()
