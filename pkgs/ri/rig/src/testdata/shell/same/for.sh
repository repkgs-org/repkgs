for f in a "b c" '' d; do show "$f"; done
show "$f"
set -- 1 '2 3'
for f in "$@"; do show "$f"; done
for f in x$(printf 'y')z "$@"
do
  if [ "$f" = 1 ]; then show one; else show "not $f"; fi
done
set --
for f in "$@"; do show never; done
touch c.o a.o B.o .h.o
for f in *.o; do show "$f"; done
for f in 1 2; do show "$f"; done > out
cat out
for f in 1 2; do cat; done < out
export f=0
for f in 5 6; do sh -c 'echo $f'; done
