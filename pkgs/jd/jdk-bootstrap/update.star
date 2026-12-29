# uptrack hook. Temurin file names spell the tag jdk-25.0.4.1+1 as 25.0.4.1_1 and the URL path
# wants + as %2B: neither is {version} nor {tag}, so the candidates carry both as extra pin keys
load("datasource.star", "versions")
load("purl.star", "purl_parse")

def resolve(pkg):
    out = []
    for found in versions(purl_parse(pkg["upstream"]["purl"])):
        v = found["tag"].replace("jdk-", "", 1)
        out.append(found | {"version": v, "path": found["tag"].replace("+", "%2B", 1), "file": v.replace("+", "_", 1)})
    return out
