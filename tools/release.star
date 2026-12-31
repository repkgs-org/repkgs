# What the upload scripts share: GitHub releases that hold files for sources.toml

# makes the release when it is not there, then uploads the files. A file with the same name is an error,
# because older commits pin what a release has. `replace`: for files that nothing pins
def upload(repo, tag, notes, files, *flags, replace = False):
    if not sh_ok("gh release view $tag -R $repo"):
        sh("gh release create $tag -R $repo --title $tag --notes $notes $flags")
    files = (["--clobber"] if replace else []) + files
    sh("gh release upload $tag -R $repo $files")

# writes a store path as a nar and gives the hash of what comes out of it, as sources.toml pins it
def nar(path, file):
    sh("nix-store --dump $path | xz -T0 -9e >$file")
    hash = sh_out("nix-store -q --hash $path")
    return sh_out("nix hash convert --hash-algo sha256 --to sri $hash")
