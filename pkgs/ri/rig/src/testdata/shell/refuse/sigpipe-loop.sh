# want: 2: sh -c 'kill -PIPE $$': exit code 141
for i in 1 2; do sh -c 'kill -PIPE $$'; touch made; done | cat
