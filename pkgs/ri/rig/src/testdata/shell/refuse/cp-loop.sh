# want: a link leads the copy into itself
mkdir d; ln -s ../n d/a; cp -rL d n || true
