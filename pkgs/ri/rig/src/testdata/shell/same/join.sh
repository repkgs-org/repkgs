x=2
cat <<-E
	a \
	b
	c $x \\
	d
	E
cat <<-'E'
	a \
	b
	E
echo $x\
 y; echo ab "c\
d" 'e\
f' "$x\
 z" \
  | cat
