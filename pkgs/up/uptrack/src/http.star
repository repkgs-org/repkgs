# Cached GET: one JSON file per URL under $XDG_CACHE_HOME/uptrack/ with etag, last-modified and
# body, so a rerun is conditional requests answered by 304 (which GitHub does not rate-limit).
load("@host", "format_time", "http_get", "now", "parse_time")

MINUTE = 60
HOUR = 60 * MINUTE
DAY = 24 * HOUR

def cache_dir():
    return getenv("XDG_CACHE_HOME", None) or getenv("HOME") + "/.cache"

def _cache_file(url):
    d = cache_dir() + "/uptrack"
    mkdir(d)
    return d + "/" + sha256(url)

# $GITHUB_TOKEN, else whatever `gh` is logged in with: 60 requests/h unauthenticated is ~30 packages
def _github_token():
    token = getenv("GITHUB_TOKEN", None)
    if token != None or not which("gh"):
        return token
    r = sh_result("gh auth token")
    return None if r.code else r.out.strip()

# JSON as its value, all else as text. The cache file is JSON: bytes that are no UTF-8 do not go in
def _body(url, r):
    kind = r.headers.get("content-type", "").split(";")[0].strip()
    if kind == "application/json" or (kind == "text/plain" and url.split("?")[0].endswith(".json")):
        return from_json(r.body)
    if attempt(to_json, r.body).ok:
        return r.body
    return "".join([c for c in r.body.elems() if ord(c) < 128])

def _save(f, old):
    write(f, to_json(old | {"fetched": format_time(now())}, indent = 2))

# struct(status, body). Younger than max_age seconds: from the cache, and no request
def http_cached(url, max_age = 10 * MINUTE):
    f = _cache_file(url)
    old = from_json(read(f)) if exists(f) else None
    if old and now() - parse_time(old["fetched"]) < max_age:
        return struct(status = 200, body = old["body"])
    token = _github_token() if url.startswith("https://api.github.com/") else None
    headers = {
        "Authorization": "Bearer " + token if token else None,
        "If-None-Match": old and old.get("etag"),
        "If-Modified-Since": old and old.get("last_modified"),
        "User-Agent": "uptrack",
        # hackage serves html unless asked for json. github.com (not the API) answers 406 to json-only
        "Accept": "application/json, */*;q=0.5",
    }
    headers = {k: v for k, v in headers.items() if v}
    got = attempt(http_get, url, headers)
    if not got.ok:
        fail("GET %s: %s" % (url, got.error.removeprefix("http_get: ")))
    r = got.value

    # an org with SAML enforcement rejects a token not authorized for it, public data is still anonymous
    if r.status == 403 and "SAML" in r.body:
        headers.pop("Authorization", None)
        r = http_get(url, headers)
    if r.status == 304:
        _save(f, old)
        return struct(status = 200, body = old["body"])
    if r.status >= 400:
        return struct(status = r.status, body = r.body)
    body = _body(url, r)
    _save(f, {"etag": r.headers.get("etag"), "last_modified": r.headers.get("last-modified"), "fetched": None, "body": body})
    return struct(status = 200, body = body)
