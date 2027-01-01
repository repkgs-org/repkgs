import sys

import markupsafe

with open(sys.argv[1], "w") as f:
    f.write(str(markupsafe.escape("<")))
