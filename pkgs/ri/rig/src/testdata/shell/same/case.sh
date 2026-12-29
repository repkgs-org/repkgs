for v in lib.so x86_64 '*' '' 'a b' a/b .h '[x]' b-c; do
  case "$v" in
    *.so) show so ;;
    x86*|aarch*) show cpu ;;
    '*') show star ;;
    '') show empty ;;
    ?' '?) show space ;;
    (a*b) show slash;;
    .*) show dot ;;
    \[x]) show bracket ;;
    [a-c]-[!d]) show range
  esac
done
case x in y) show no ;; esac
case x in x) ;; *) show no ;; esac
case "a
b" in a*b) show nl ;; esac
