x='a  b'; y=; z='*'
show "$x" '$x' "a\$b\\c\d" a\ b "" "$y" "$z" x"$y"y "$x"'q'"$y"
show a{b,c} a#b "#c" '#d' # a comment
show "$(printf 'one\n\ntwo\n\n\n')" "$(printf '')" "$( show "in $(show "$x")" )"
show "cost: $ 5" "$" a$ "a
b" 'c
d' ef "g\
h"
show = == a=b -n -- - [ ] ] ! {} a} "é" \* \? \[a]
show "${y:-d}" "${x:-d}" "${none:-e f}" "${none:-}" "${none:-$x}" "${none:-$(show 1)}" "${none:-a\}b}"
set -- 'a b' '' '*' -n
show "$@"
show x "$@" y
set --
show "$@"
show "$@" z
