# want: t:2: test -f x: exit code 1
true | for i in a; do test -f x && echo n; done
echo go
