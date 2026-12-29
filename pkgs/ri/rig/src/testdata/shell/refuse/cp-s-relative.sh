# want: 2: cp: -s wants an absolute path
echo hi > a; if cp -s a b; then echo y; else echo n; fi
