# want: are the same file
echo 1 > a; ln -s a l; cp -lf a l || true
