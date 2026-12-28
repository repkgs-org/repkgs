mkdir d x$v; echo 1 > f$v; echo 2 > d/g$v
cat f$v; cp f$v d/copy$v; mv f$v m$v; ls d x$v; cat d/*
rm m$v d/copy$v; ls d
touch a b c 'a b'
show d/*$v
