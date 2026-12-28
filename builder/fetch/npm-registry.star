# npm registry naming shared by the pnpm, bun and deno producers (npm's own lock carries full URLs)

REGISTRY = "https://registry.npmjs.org"

# "@scope/name@1.2.3" | "name@1.2.3" -> (name, version): the version starts at the last "@" past position 0
def split_id(id):
    at = id.rfind("@")
    if at < 1:
        fail("no version in the npm package", id)
    return id[:at], id[at + 1:]

# the registry's canonical tarball location (scoped packages drop the scope in the file name)
def tarball_url(name, version, registry = ""):
    base = registry.rstrip("/") or REGISTRY
    return "%s/%s/-/%s-%s.tgz" % (base, name, name.split("/")[-1], version)

# "@scope/name" as one path component / store name part
def flat_name(name):
    return name.replace("/", "+", 1)
