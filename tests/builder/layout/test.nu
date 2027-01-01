# finish.nu layout-check: only known folders at the root of an output, unless the package declares more
use finish.nu [layout-check]
use checks.nu *

let out = (mktemp -d)
for d in [bin lib libexec share etc include nix-support] { mkdir $"($out)/($d)" }
layout-check $out
mkdir $"($out)/conf"
"1" | save $"($out)/.hidden"
fails "folder and hidden file" { layout-check $out }
fails "one of them declared" { layout-check $out [conf] }
layout-check $out [conf .hidden]
layout-check $out true
let msg = (try { layout-check $out; "" } catch {|e| $e.msg })
assert $"names both: ($msg)" ($msg =~ "conf" and $msg =~ '\.hidden')
mkdir $"($out)/lib64"
assert "lib64 has its own hint" ((try { layout-check $out; "" } catch {|e| $e.msg }) =~ "--libdir")
done
