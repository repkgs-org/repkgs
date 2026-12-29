x=local; sh -c 'echo "${x-unset}"'
export x; sh -c 'echo "$x"'
x=new; sh -c 'echo "$x"'
export y=1 z="a b"; sh -c 'echo "$y $z"'
A=1 B="2 3" sh -c 'echo "$A $B"'; show "${A:-gone}"
x=once sh -c 'echo "$x"'; sh -c 'echo "$x"'
show "$(export x=sub; sh -c 'echo "$x"')" "$x"
mkdir bin; printf '#!/bin/sh\necho "prog $1"\n' > bin/prog; chmod +x bin/prog
PATH="$PWD/bin:$PATH"
prog 1
PATH="$PWD/bin:$PATH" prog 2
command prog 3
./bin/prog 4
command -v none-such || show "not there"
if command -v prog > /dev/null; then show there; fi
a=1; b="$a$a"; show "$b"
E= sh -c 'echo "[${E-unset}]"'
