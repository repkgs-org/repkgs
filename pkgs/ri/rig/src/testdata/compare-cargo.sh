#!/usr/bin/env bash
# The port of the cargo producer against builder/fetch/cargo.nu: both must give jig the same bytes.
# usage: compare-cargo.sh RIG NU SEED SOURCE...    SOURCE: a directory with a Cargo.lock
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); builder=$here/../../../../../builder
rig=$1 nu=$2; export seed=$3 system=x86_64-linux jig=none; shift 3
tmp=$(mktemp -d); mkdir "$tmp/bin"
cp "$here/fake-jig.py" "$tmp/bin/jig"; chmod +x "$tmp/bin/jig"
python3 -I -c 'import re,sys; sys.stdout.write(re.search(r"const ASSEMBLE = \x27(.*?)\x27\n", open(sys.argv[1]).read(), re.S).group(1))' "$builder/fetch/dyn-drv.nu" > "$tmp/assemble"
export PATH=$tmp/bin:$PATH assemble=$tmp/assemble
for source in "$@"; do
  export source; : > "$tmp/nu.log"; : > "$tmp/rig.log"
  JIGLOG=$tmp/nu.log "$nu" --no-config-file "$builder/fetch/cargo.nu"
  JIGLOG=$tmp/rig.log "$rig" "$here/../lib/fetch/cargo.star"
  cmp "$tmp/nu.log" "$tmp/rig.log"
  echo "same: $(wc -c < "$tmp/nu.log") bytes, $source"
done
