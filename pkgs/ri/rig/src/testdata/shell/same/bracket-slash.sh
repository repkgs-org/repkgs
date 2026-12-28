for v in a/b axb 'a[' a]b; do
  case "$v" in a[/]b) echo 1 ;; a[x/]b) echo 2 ;; a[]]b) echo 3 ;; *) echo 4 ;; esac
done
x=a/b; echo "${x%[/]*}" "${x#*[!a]}"
