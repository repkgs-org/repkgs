# want: 2: the pattern 
x=$(printf 'a\251'); y=$(printf '\251'); echo "${x%"$y"}"
