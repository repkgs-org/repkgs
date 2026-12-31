# the Makefile knows mingw, not the msvc ABI. What etc/luavs.bat did: a lua54.dll with its
# import library, lua.exe against it, luac.exe static (it uses internals the dll hides)
def msvc(c):
    cd(c.src + "/src")
    lists = re_find_all("(?m)^(?:CORE_O|LIB_O)=\\s*(.*)$", read("Makefile"))
    objs = [o[0] for m in lists for o in re_find_all("\\S+", m[1])]
    for o in objs + ["lua.o", "luac.o"]:
        sh("cc -O2 -DNDEBUG -DLUA_BUILD_AS_DLL -c $src_c -o $o", src_c = o.replace(".o", ".c", 1))
    sh("cc -shared -o lua54.dll $objs -Wl,-implib:lua54.lib")
    sh("cc -o lua.exe lua.o lua54.lib")
    sh("cc -o luac.exe luac.o $objs")
