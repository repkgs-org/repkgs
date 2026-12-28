# want: 2: the pattern ? with "a\xe9", which is not UTF-8
x=$(printf 'a\351'); echo "${x%?}"
