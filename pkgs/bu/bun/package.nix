# Upstream's binary under our dynamic linker, for the bun build system. Building it from source is in
# docs/plan.md
{
  package,
}:
package {
  name = "bun";
  prebuilt = true;
  install."bin/bun" = "bun";
  links."bin/bunx" = "bun";
  tests.version = true;
}
