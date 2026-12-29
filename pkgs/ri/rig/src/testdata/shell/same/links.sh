echo 1 > a; ln -s a l; mkdir d e; ln -s ../a d/a; ln -s none n
ln -f l l || echo same; ln -f n n || echo same; ln -fn e e || echo dir; ln -f d/a d || echo same
cp -a a d/a || echo same; cp -r a d/a || echo same; cp -P a l || echo same
mv l a || echo same; cp -a l a || echo same; cp -P l a || echo same; cp -r l a || echo same; cat a
mkdir s t; echo 5 > s/f; mkdir t/s; ln -s ../../s/f t/s/f; cp -a s t || echo same; cat s/f
mkdir x w; echo 1 > x/a; cp missing/a x/a w || true; mv missing/a x/a w || true
mkdir -p g w2/g h/i; mv g w2; mv h w2/g; mkdir g; echo 1 > w2/g/z; mv g w2 || echo full
echo 9 > q; ln q q2; ln -f q q2; ln -f a q2; cat q q2; mv a l; ls -a
echo 7 > r; echo 8 > r2; ln r2 r3; cp -a r r2; cat r3; ln -s r3 r4; ln r3 r5; cp -a r r4; cat r5
ln -s r5 r6; mv r6 r3; ln -s o o; cp r o || echo loop; cp -f r o
mkdir u; ln -s u v; echo 1 > a1; mv v a1 v; ls u; ln -s u v; ln -s ../r u/k; cp -a v/k v; cp -a u/k u || echo same
echo 1 > h; ln h h2; mkdir k; ln -s none k/h; cp -a h h2 k || echo nothing; cp -a h h k || echo nothing
rm k/h; ln -s ../k k/h; cp -a h k || echo dir; cp -f h h2 k || echo dir

# a link with two names leads to two files, so cp has something to do
mkdir two two/e
echo 1 > two/a
echo 2 > two/e/a
cd two
ln -s a l
ln l e
cp l e
cat e/a
cd ..
