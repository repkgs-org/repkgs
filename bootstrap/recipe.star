# The files of one recipe, $layout {path: file}, as a folder
def main():
    for path, file in from_json(getenv("layout")).items():
        to = getenv("out") + "/" + path
        mkdir(to.rpartition("/")[0])
        cp(file, to)
