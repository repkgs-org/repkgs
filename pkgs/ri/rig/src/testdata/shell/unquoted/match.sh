for t in '' 'a b' '*' x; do
  case $t in $v) show same ;; *) show other ;; esac
done
[ $v = "$v" ] && show equal
[ -n $v ] || show empty
[ -z $v ] || show full
