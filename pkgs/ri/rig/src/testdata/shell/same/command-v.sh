command -v cd; command -v set; command -v export; command -v command; command -v echo; command -v [
printf '#!/bin/sh\n' > p; chmod 755 p; command -v ./p; command -v "$PWD/p" | sed "s,$PWD,,"
command -v none-such || echo no; command -v ./none || echo no; touch q; command -v ./q || echo no
