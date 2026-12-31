show $v
show a$v $v$v x"$v"$v 'q'$v.h
show $(printf %s "$v") a$(printf %s "$v")b
w=$v; show $w
export e=$v; sh -c 'printf "[%s]\n" "$e"'
X=$v sh -c 'printf "[%s]\n" "$X"'
basename x/a$v; dirname a$v/b
for i in $v b; do show $i; done
printf '[%s]' $v; printf '\n'
