load("core.star", "edit")

def compile_et_dir(c):
    here = 'DIR=$(cd "$(dirname "$0")/.." && pwd -P)'
    edit(c.out + "/bin/compile_et", lambda text: text.replace("DIR=" + c.out, here, 1))
