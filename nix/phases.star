# the builder of nix/phases.nix
def main():
    a = from_json(read(getenv("NIX_ATTRS_JSON_FILE")))
    write("phases.json", a["phases"])
    print("%d packages" % len(from_json(a["phases"])))
    sh("$rig check --phases phases.json", rig = rig_exe())
    write(a["outputs"]["out"], "")
