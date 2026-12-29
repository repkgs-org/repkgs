mkdir -p a/b; ln -s a/b l
top="$PWD"
cd a; cd b; show "${PWD#"$top"}"; cd ..; show "${PWD#"$top"}"
cd "$top/l"; show "${PWD#"$top"}"; cd ..; show "${PWD#"$top"}"
cd ./a/../a/b/; show "${PWD#"$top"}"; sh -c 'echo "${PWD##*/}"'
show "$(cd "$top"; show "${PWD#"$top"}")" "${PWD#"$top"}"
cd "$top"
if cd none 2>/dev/null; then show no; else show stay; fi
show "${PWD#"$top"}"
touch here; cd a; touch b/in; cd "$top"; ls a/b
