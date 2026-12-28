touch f; echo x > g; mkdir d; ln -s none dead; ln -s g l; chmod 644 f; printf '' > e; chmod 755 e
t="-f"
for x in f g d dead l none e; do
  [ -e "$x" ] && echo "e $x"
  [ -f "$x" ] && echo "f $x"
  [ -d "$x" ] && echo "d $x"
  [ -L "$x" ] && echo "L $x"
  [ -h "$x" ] && echo "h $x"
  [ -s "$x" ] && echo "s $x"
  test -x "$x" && echo "x $x"
  test -r "$x" && echo "r $x"
done
[ a ] && echo 1; [ "" ] || echo 2; [ -n a ] && echo 3; [ -z "" ] && echo 4; [ ! a ] || echo 5
[ a = a ] && echo 6; [ a != b ] && echo 7; [ ! a = b ] && echo 8; [ "$t" = -f ] && echo 9; [ -n ] && echo 10
[ 2 -lt 10 ] && echo 11; [ 010 -eq 10 ] && echo 12; [ -1 -le 1 ] && echo 13; [ 3 -ge 4 ] || echo 14; [ 3 -ne 4 ] && echo 15
[ ! = b ] || echo 16; [ ! = ! ] && echo 17; [ "" = "" ] && echo 18; [ "a b" = "a b" ] && echo 19; [ ! ] && echo 20
[ ! -f none ] && echo 21; [ ! ! a ] && echo 22; [ ! "" ] && echo 23; [ 4 -gt 3 ] && echo 24
echo end
