# want: a link leads the copy into itself
# n is there for ln: Windows has other links for directories than for files
mkdir d n; ln -s ../n d/a; rm -r n; cp -rL d n || true
