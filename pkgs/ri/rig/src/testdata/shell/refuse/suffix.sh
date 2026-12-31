# want: write $(basename $x .so)
x=1; echo "${x%.so}"
