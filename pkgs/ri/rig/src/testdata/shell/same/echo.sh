echo; echo a  b "c  d"; echo -n x; echo -n; echo - -n a; echo "a -n"; echo 'a\d\q' "é"
printf 'a\tb\\n\n'; printf '%s\n' a 'b c' '' 'd\ne'; printf '%s-%s\n' 1 2 3; printf '%%|%5s|%-5s|%.2s|\n' ab cd efg
printf '%d %05d %+d %x %X %o %#x\n' 42 42 42 255 255 8 255; printf '%d\n' 0x10 010 -5; printf '%b\n' 'a\tb\\c' 'x\0101'
printf 'none\n'; printf '\101\60\n'; printf -- '-x\n'; printf '%s'; printf '[%d]\n' ''"1"; printf '%5d|%-5d|\n' 1 2
printf '%s %s\n' a; printf 'a\n' ; printf "%s\n" "%s"
