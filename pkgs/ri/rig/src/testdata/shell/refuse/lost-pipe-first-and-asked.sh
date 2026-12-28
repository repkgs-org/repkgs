# want: t:2: false: exit code 1
if if true; then false && true; fi | cat; then echo go; fi
