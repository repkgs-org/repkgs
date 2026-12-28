# want: t:2: false: exit code 1
true | if true; then false && true; fi
echo go
