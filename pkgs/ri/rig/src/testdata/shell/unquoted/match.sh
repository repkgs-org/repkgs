for t in '' 'a b' '*' x; do
  case $t in $v) show same ;; *) show other ;; esac
done
s=pre$v; show ${s%$v} ${s#pre}
t=$v.end; show ${t#$v}
[ $v = "$v" ] && show equal
[ -n $v ] || show empty
[ -z $v ] || show full
cat <<E
$v
E
