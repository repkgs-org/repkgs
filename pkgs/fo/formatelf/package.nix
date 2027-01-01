# A reimplementation of patchelf. Called as `auto-formatelf`, it gives foreign ELF files our interpreter and a
# RUNPATH for the given library directories
{
  package,
  buildPkgs,
  platform,
  on,
}:
package {
  name = "formatelf";
  uses = [ "cargo" ];
  # finish.luau needs it on Linux before llvm + rust exist
  cargo = on (platform.os == "linux") { tool = buildPkgs.rust-bootstrap; };
  links."bin/auto-formatelf" = "formatelf";
  links."bin/patchelf" = "formatelf";
  bin = [
    "formatelf"
    "auto-formatelf"
  ];
}
