# want: 2: sh -c 'echo partial; kill -PIPE $$': exit code 141
sh -c 'echo partial; kill -PIPE $$' > out | cat
