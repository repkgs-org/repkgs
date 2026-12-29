true && show 1; false || show 2; true || show 3; false && show 4
false || true && show 5
true && false || show 6
! false && show 7
! false; show 8
if true; then show a; elif true; then show b; else show c; fi
if false; then show a; elif true; then show b; else show c; fi
if false; then show a; elif false; then show b; else show c; fi
if false; then show a; fi
if ! false; then show d
fi
if false || true
then
  show e
fi
if x=$(false); then show no; else show yes; fi
x=$(printf v; false) || show "lost $x"
x=$(printf w) && show "kept $x"
x=pre$(printf a)$(true) || show no
show "$x"
[ -f none ] && show no
show end
