echo a > f; echo b >> f; echo c >>f; cat f
cat < f
cat f - < f
> empty
[ -s empty ] || show empty
sh -c 'echo out; echo err >&2' > o 2> e
cat o e
sh -c 'echo out; echo err >&2' > both 2>&1
cat both
sh -c 'echo out; echo err >&2' 2>&1 > o2 | sed 's/^/p:/'
echo x 1>&2
if true; then echo in; sh -c 'echo e2 >&2'; fi > g 2>&1
cat g
case a in a) cat ;; esac < g > h
cat h
echo to-null > /dev/null
v="a b"
echo 1 > "$v"; cat "a b"
if cat < none 2>/dev/null; then show no; else show absent; fi
echo 2>k; cat k
echo a2>k; cat k
