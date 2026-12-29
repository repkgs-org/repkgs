# want: two sources have this name
mkdir x y d; echo 1 > x/a; echo 2 > y/a; cp x/a y/a d || true
