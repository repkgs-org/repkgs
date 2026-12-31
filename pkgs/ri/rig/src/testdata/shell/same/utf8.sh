for v in é e 日本 aé éa '' ü; do
  case "$v" in ?) echo one ;; ??) echo two ;; *) echo more ;; esac
  case "$v" in [é]) echo set ;; [!é]) echo other ;; [aéü]?) echo set2 ;; *é) echo end ;; esac
done
x=$(printf 'a\351b'); case "$x" in a*b) echo bytes ;; esac
touch é.h ab.h üb.h; show ?.h ??.h [é]* [!a]*
