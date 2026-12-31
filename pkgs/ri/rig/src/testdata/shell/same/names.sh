for p in /a/b.so /a/b/ a/b a / // ./a a/. ..; do show "$(dirname "$p")" "$(basename "$p")"; done
show "$(basename /a/b.so .so)" "$(basename .so .so)" "$(basename a/b.so.6 .so)" "$(basename b/ b)" "$(basename a b)"
show "$(dirname "a b/c d")" "$(basename "a b/c d" " d")"
mkdir real; echo x >real/f; ln -s real l; ln -s l/f m; ln -s none n
show "$(readlink l)" "$(readlink m)" "$(readlink n)" "$(basename "$(realpath m)")"; test "$(realpath m)" = "$(realpath real/f)" && echo same
readlink real 2>/dev/null || echo no link
t=$(mktemp -d); test -d "$t" && rm -r "$t" && echo made
dirname -- "a b/c"; basename -- a/b.c .c; rm -f; rm -f --
x=$(false) y=2 || echo caught; x=$(true) y=2 && echo fine
