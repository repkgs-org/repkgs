# a command goes on after a file that fails
echo a > a; echo b > b; mkdir d
cp missing a d || echo 1
mv missing b d || echo 2
ln -s "$PWD/d" a d || echo 3
ln missing d/b d2 || echo 4
mkdir d e f || echo 5
touch none/x g || echo 6
cat missing d/a none d/b || echo 7
chmod 600 missing d/b || echo 8
mkdir r r2; echo 1 > r/1; echo 2 > r/2; echo 3 > r/3; chmod 000 r/2; mkdir r/s; chmod 750 r
cp -r r r2 || echo 9
chmod 600 r/2; chmod 000 r2/r/2 || true
chmod -R u+rw r r2
rm missing a || echo 10
cp r/1 missing r/3 e || echo 11
