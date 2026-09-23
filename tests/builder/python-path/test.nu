# env.nu python-path: a build without the python build system imports modules of its build tools
use checks.nu *

assert "generator imports markupsafe" ((open --raw $"($env.pkg)/share/generated") == "&lt;")
let dirs = (open --raw $"($env.pkg)/share/path" | split row ":")
# cpython is a build tool too, but its site-packages has only a README
assert $"only directories with modules: ($dirs)" (($dirs | length) == 1 and $dirs.0 =~ python-markupsafe)
done
