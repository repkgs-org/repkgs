# Package-URL, https://github.com/package-url/purl-spec: pkg:type/namespace/name@version?k=v&k=v#subpath
# We use purls as identities only: version and subpath are accepted and dropped.

def _url_decode(s):
    parts = s.split("%")
    return parts[0] + "".join([chr(int(p[:2], 16)) + p[2:] for p in parts[1:]])

# {type, namespace, name, qualifiers}
def purl_parse(s):
    m = re_find("(?i)^pkg:/*([^/]+)/([^?#]+?)(?:\\?([^#]*))?(?:#.*)?$", s.strip())
    if not m:
        fail("not a purl: " + s)
    segs = [_url_decode(p) for p in m[2].split("/") if p]
    return {
        "type": m[1],
        "namespace": "/".join(segs[:-1]),
        "name": segs[-1].split("@")[0],
        "qualifiers": {k: _url_decode(v) for _, k, v in re_find_all("([^&=]+)=([^&]*)", m[3])},
    }
