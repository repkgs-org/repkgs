# want: would be a link to itself
echo 1 > a; ln -s a l; ln -f l a || true
