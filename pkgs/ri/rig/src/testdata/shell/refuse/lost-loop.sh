# want: 2: [ a = b ]: exit code 1
for f in a b; do [ $f = b ]; done || true