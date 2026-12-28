# Producer for fetch.windowsSdk { manifest, arch }: VisualStudio.vsman (sources.toml) pins every
# payload by sha256. Selected like xwin: the newest VC CRT (headers with the STL, <arch> Desktop and
# Store libs, the redistributable DLLs) as .vsix, and from the newest Win11 SDK the header/lib/UCRT .msi plus all of its
# cabinets (an .msi names the ones it needs only inside itself; unused ones cost a download, not
# output). winsdk-assemble.star unpacks.
load("./dyn-drv.star", "collect", "fetchurls")

MSIS = [
    "Windows SDK Desktop Headers x86",
    "Windows SDK Desktop Headers {arch}",
    "Windows SDK Desktop Libs {arch}",
    "Windows SDK OnecoreUap Headers x86",
    "Windows SDK OnecoreUap Headers {arch}",
    "Windows SDK for Windows Store Apps Headers",
    "Windows SDK for Windows Store Apps Headers OnecoreUap",
    "Windows SDK for Windows Store Apps Libs",
    "Universal CRT Headers Libraries and Sources",
]

def newest(versions):
    return sorted(versions, key = lambda v: [int(n) for n in v.split(".")])[-1]

# the first group of `pattern` in each text that matches
def matches(pattern, texts):
    found = [re_find(pattern, t) for t in texts]
    return [m[1] for m in found if m]

def payload(p, kind, file = None):
    return dict(file = file or p["fileName"], url = p["url"], sha256 = p["sha256"], kind = kind)

def main():
    cpu = getenv("arch")
    arch = {"x86_64": "x64", "aarch64": "arm64"}.get(cpu)
    if not arch:
        fail("windows-sdk: Microsoft ships no %s SDK" % cpu)
    pkgs = {}
    for p in from_json(read(getenv("manifest")))["packages"]:
        if p.get("language") == None:
            pkgs.setdefault(p["id"], p)

    crt = newest(matches(
        "^Microsoft\\.VisualStudio\\.Component\\.VC\\.([0-9.]+)\\.x86\\.x64$",
        pkgs["Microsoft.VisualStudio.Product.BuildTools"]["dependencies"].keys(),
    ))

    # Microsoft's ids: x64.Desktop but ARM64.Desktop, and Redist.X64 / Redist.ARM64
    crt_arch = "ARM64" if arch == "arm64" else arch
    wanted = [
        payload(pkgs["Microsoft.VC.%s.CRT.%s.base" % (crt, k)]["payloads"][0], "crt")
        for k in ("Headers", crt_arch + ".Desktop", crt_arch + ".Store", "Redist." + arch.upper())
    ]
    sdk_id = "Win11SDK_" + newest(matches("^Win11SDK_([0-9.]+)$", pkgs.keys()))
    sdk = {}
    for p in pkgs[sdk_id]["payloads"]:
        sdk.setdefault(p["fileName"].replace("\\", "/").split("/")[-1], p)
    for name in MSIS:
        file = name.replace("{arch}", arch) + "-x86_en-us.msi"
        wanted.append(payload(sdk[file], "msi", file))
    wanted += [payload(p, "cab", file) for file, p in sdk.items() if file.endswith(".cab")]

    fetched = fetchurls(wanted)
    log("windowsSdk: CRT %s, %s for %s" % (crt, sdk_id, arch))
    collect(
        "windows-sdk-" + cpu,
        [],
        [f["drv"] for f in fetched] + [getenv("sevenzip_drv")],
        script = "winsdk-assemble.star",
        attrs = dict(
            sevenzip = getenv("sevenzip"),
            payloads = [dict(file = f["file"], kind = f["kind"], out = f["out"]) for f in fetched],
        ),
    )
