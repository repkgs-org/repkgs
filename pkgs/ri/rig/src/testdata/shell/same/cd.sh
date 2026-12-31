mkdir top; cd top
mkdir -p a/b; ln -s a/b l
top="$PWD"
cd a; cd b; show "$(basename "$PWD")"; cd ..; show "$(basename "$PWD")"
cd "$top/l"; show "$(basename "$PWD")"; cd ..; show "$(basename "$PWD")"
cd ./a/../a/b/; show "$(basename "$PWD")"; sh -c 'basename "$PWD"'
show "$(cd "$top"; show "$(basename "$PWD")")" "$(basename "$PWD")"
cd "$top"
if cd none 2>/dev/null; then show no; else show stay; fi
show "$(basename "$PWD")"
touch here; cd a; touch b/in; cd "$top"; ls a/b
