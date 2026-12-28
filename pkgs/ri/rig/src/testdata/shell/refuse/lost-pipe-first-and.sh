# want: t:2: false: exit code 1
if true; then false && true; fi | cat
echo go
