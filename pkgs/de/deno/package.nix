# Upstream's binary under our dynamic linker, for the deno build system. Building it from source is in
# docs/plan.md
{
  package,
  pkgs,
}:
package {
  name = "deno";
  prebuilt = true;
  dependencies = [ pkgs.libgcc-shim ]; # upstream links libgcc_s.so.1 for unwinding
  install."bin/deno" = "deno";
  tests.version = true;
}
