printf 'b\na\n' | sort | cat
printf 'b\na\n' |
  sort
x=1
x=2 | cat
show "$x"
echo a | if true; then cat; echo b; fi | sed 's/$/!/'
yes | head -n 2
seq 1 100000 | tail -n 1
seq 1 100000 | head -n 1
if echo abc | grep -q b; then show found; fi
if echo abc | grep -q x; then show no; else show absent; fi
! echo abc | grep -q x
y=$(seq 1 20000 | cat); show "${y%"
"*}" | tail -c 20
cd / | cat
show "${PWD%/*}" > /dev/null
