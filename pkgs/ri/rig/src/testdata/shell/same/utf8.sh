for v in é e 日本 aé éa '' ü; do
  case "$v" in ?) echo one ;; ??) echo two ;; *) echo more ;; esac
  case "$v" in [é]) echo set ;; [!é]) echo other ;; [aéü]?) echo set2 ;; *é) echo end ;; esac
  printf '%s\n' "${v%?}" "${v#?}" "${v%[é本]}" "${v#[!a]}" "${v%é}" "${v#*}"
done
x=$(printf 'a\351b'); printf '%s\n' "${x%b}" "${x#a*}" | od -c
touch é.h ab.h üb.h; show ?.h ??.h [é]* [!a]*
