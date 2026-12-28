mkdir a; mkdir -p a/b/c a/b; mkdir -p x/y z
echo 1 > a/one; echo 2 > a/b/two; echo 3 > 'a/b/c/th ree'; chmod 755 a/one; chmod 444 a/b/two; ln -s one a/link; ln -s b a/dir
cp a/one new; cp a/one x; cp a/one a/b/two z; cp a/link followed; cp -L a/link followed2; cp -P a/link kept
cp -r a copy; cp -r a x; cp -r a/. dots; cp -R a/b x/y/; cp -r a/b/ slash; cp -rL a deref
cp -rp a pres; cp -a a arch; cp -a a/link archlink; cp -p a/b/two ptwo
echo over > new; cp new z/one; cat z/one; cp -f new z/two; cat z/two
cp -r --no-preserve=mode a nomode
cp -rs "$PWD/a" syms; cp -rl a hard; cp -rsf "$PWD/a" z/; cp -rlf a hard2
mv new moved; mv moved x; mv x/moved z/again; mv -f z/again x/y; mv x/y/ y2; mv a/one a/b/two y2/
ln -s t s1; ln -sf u s1; ln -s "$PWD/z" zl; ln -sf v zl; ln -sfn w zl; ln y2/one h1; ln -f y2/two h1; ln -s ../q z; ln -s q1 q2 z; ln y2/one z/h2; ln -s /etc/hosts
touch t1 t2 "t 3"; touch -d @1000000000 t1
rm t2; rm -f t2 none; rm -r copy/b; rm -rf copy none dots; rm a/link a/dir; rm -rf arch pres/b
ln -s z zd; rm zd; touch z/keep; ln -s z zd; rm -rf zd; ls z
