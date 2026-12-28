cp /dev/null empty; echo x > full; cp /dev/null full
echo hi > a; cat a >> a || echo same; cat a - < a >> a || echo same; cat < a >> a || echo same
echo hi > b; cat b > b; cat a b >> b || echo same; cat a a > c
echo 1 > f; ln -s f l; ln -sf l f || echo same; ln -sf f f || echo same; ln -f f f || echo same; cat f
ln f f2; ln -sf f f2; ln f f3; ln -f f f3; echo 2 > f4; ln -s f4 l4; ln -sf f l4
ln -s f g; ln -sf f g; ln -sf "$PWD/f" g; ln -s none g2; ln -sf f g2; ln -s f d1; ln -sf d1 g2
echo 1 > m; ln m m2; mv m m2 || echo same
mkdir no; chmod 600 no
if [ "$(id -u)" = 0 ]; then echo out; elif cd no; then echo in; else echo out; fi
chmod 700 no
