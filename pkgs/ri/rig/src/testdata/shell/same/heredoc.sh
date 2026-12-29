x='v $x "q"'
cat <<END
a $x "b" 'c' \$x \\ \a ${x:-n} $(echo sub "$x")
	tab
line \
goes on
END
cat <<'END'
a $x \$x `no` \
END
cat <<-END
	one
		two $x
	END
cat <<A; cat <<"B B"
in a
A
in b $x
B B
cat <<E | sed 's/^/>/' && echo after
piped
E
if true; then
cat <<E
nested
E
fi
show "$(cat <<E
sub $x
E
)"
cat <<E
E
