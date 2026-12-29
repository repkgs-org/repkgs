mkdir -p d/e "d f" .hid
touch -- d/b.h d/a.h d/B.h d/.x.h d/e/z.h 'd f/q r.h' '-n' a1 a2 a10 'a*' .dot x]y
d=d
show d/*.h ./d/*.h "$d"/*.h */*.h d/e/*.h d/*/z.h
show a? a[12] a[!1]* a\* 'a'* [a-b]? *]y
show .d* .[!.]* */ d*/
show "$PWD"/d/a* | sed "s,$PWD,,g"
rm -- *n
show *
ln -s d l
show l/* l*/
