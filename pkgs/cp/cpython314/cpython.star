load("core.star", "base", "note", "parent")
load("msbuild.star", "evaluate", "win_path")

# PCbuild/python.props reads the version out of patchlevel.h with property functions. The same
# numbers from the package version, as MSBuild global properties
def properties(c):
    version = c.spec["version"]
    _, major, minor, micro, level_name, serial = re_find("^(\\d+)\\.(\\d+)\\.(\\d+)(a|b|rc)?(\\d+)?$", version)
    level = {"a": 10, "b": 11, "rc": 12}.get(level_name, 15)
    serial_number = int(serial or "0")
    props = {
        "Configuration": "Release",
        "Platform": "x64",
        "PlatformToolset": "ClangCL",
        "MajorVersionNumber": major,
        "MinorVersionNumber": minor,
        "MicroVersionNumber": micro,
        "ReleaseLevelName": level_name + serial,
        "_ReleaseLevel": "",
        "ReleaseSerial": str(serial_number),
        "ReleaseLevelNumber": str(level),
        "PythonVersionHex": str(int(major) << 24 | int(minor) << 16 | int(micro) << 8 | level << 4 | serial_number),
        "Field3Value": str(serial_number + level * 10 + int(micro) * 1000),
        "OverrideVersion": version,
        "PySourcePath": c.src + "/",
        "Py_OutDir": c.build + "/out",
        "Py_IntDir": c.build + "/obj",
        "IncludeSSL": "false",
        "IncludeTkinter": "false",
        "IncludeTests": "false",
        "IncludeCTypes": "false",
        "IncludeUwp": "false",
    }
    c.set_spec("vcxproj.properties", props | c.options.vcxproj.properties)

# _freeze_module.vcxproj builds a host _freeze_module.exe and runs it over its <None> and
# <GetPath> items. Cross, the build python's Programs/_freeze_module.py writes the same headers
# (marshal of the same version), which is what PCbuild does for ARM64 too
def frozen_modules(c):
    dir = c.src + "/PCbuild"
    r = evaluate(dir + "/_freeze_module.vcxproj", c.options.vcxproj.properties)
    mods = [i for i in r.items if i["type"] in ("None", "GetPath") and "ModName" in i["meta"]]
    note("freeze", "%d modules with the build python" % len(mods))
    for m in mods:
        out = win_path(m["meta"]["OutFile"], dir)
        mkdir(parent(out))
        sh(
            "python3 $script $name $path $out",
            script = c.src + "/Programs/_freeze_module.py",
            name = m["meta"]["ModName"],
            path = m["path"],
        )

# zlib-ng.vcxproj's _EnsureZlibH targets: zlib.h and zlib-ng.h from the .h.in, no symbol prefix
def zlib_ng_headers(c):
    dir = c.src + "/PCbuild"
    p = c.options.vcxproj.properties
    d = win_path(evaluate(dir + "/zlib-ng.vcxproj", p).props["GeneratedZlibNgDir"], dir)
    mkdir(d)
    for h in ("zlib", "zlib-ng"):
        write("%s/%s.h" % (d, h), read("%s/%s.h.in" % (p["zlibNgDir"], h)).replace("@ZLIB_SYMBOL_PREFIX@", ""))

# what PC/layout (the installer's tree) makes of the build directory: python.exe, python3*.dll
# at the root, extension modules in DLLs\, the stdlib in Lib\, headers in include\, import libraries in libs\
def windows_layout(c):
    mkdir(c.out + "/libs")
    for f in glob(c.out + "/lib/*.lib"):
        mv(f, c.out + "/libs/")
    rm("-rf", c.out + "/lib")
    cp("-r", c.src + "/Lib", c.out + "/Lib")
    rm("-rf", c.out + "/Lib/test", glob(c.out + "/Lib/**/__pycache__", dirs = True))
    mkdir(c.out + "/include")
    headers = glob(c.src + "/Include/*") + glob(c.src + "/Include/*", dirs = True)
    cp("-r", headers, c.src + "/PC/pyconfig.h", c.out + "/include/")

# build-details.json (PEP 739) records the paths of the python that ran the generator, under
# cross the build machine's: ours by layout, relative as --relative-paths would write them
def build_details(c):
    f = glob(c.out + "/lib/python3.*/build-details.json")[0]
    py = base(parent(f))
    details = from_json(read(f))
    details["libpython"].pop("static")
    details |= {"base_prefix": "../..", "base_interpreter": "./bin/" + py}
    details["libpython"] |= {"dynamic": "./lib/lib%s.so" % py, "dynamic_stableabi": "./lib/libpython3.so"}
    details["c_api"] = details.get("c_api", {}) | {"headers": "./include/" + py, "pkgconfig_path": "./lib/pkgconfig"}
    write(f, to_json(details, indent = 2))
