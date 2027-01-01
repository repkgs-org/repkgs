# A development shell from this set's packages, for flakes that do not want nixpkgs' mkShell
#
# `nix develop` never runs the builder. It replaces the arguments with its own get-env.sh, builds that, and
# reads the environment back. This has two consequences:
#
#   - The builder must be called `bash`, or nix refuses with "'nix develop' only works on derivations that use
#   'bash' as their builder". So a normal package, built by luau-host, cannot be entered
#   - There is no stdenv or setup script, so PATH and the search paths are plain variables here
#
# `nix develop` prepends our PATH to the caller's and evaluates `shellHook` on entry
{
  platform,
  toolchain,
  bash,
  lib,
}:
{
  name ? "repkgs-shell",
  # bin/ of each goes on PATH, lib/pkgconfig on PKG_CONFIG_PATH
  packages ? [ ],
  # Adds the cc wrapper that builds the packages. Use false for a shell that compiles nothing
  cc ? true,
  # More environment variables, and a script to run on entry
  env ? { },
  shellHook ? "",
}:
let
  all = packages ++ lib.on cc [ toolchain ];
  under = sub: lib.join ":" (map (p: "${p}/${sub}") all);
  shell = derivation (
    {
      inherit name shellHook;
      inherit (platform) system;
      # Nix only sets `$outputs` for derivations that name their outputs. get-env.sh needs it to know where to
      # write, and `nix develop` otherwise fails with "failed to produce output path"
      outputs = [ "out" ];
      builder = "${bash}/bin/bash";
      # Only runs when somebody builds the shell
      args = [
        "-c"
        "echo 'this is a dev shell, enter it with `nix develop`' >&2; exit 1"
      ];
      PATH = under "bin";
      PKG_CONFIG_PATH = under "lib/pkgconfig";
      CMAKE_PREFIX_PATH = lib.join ":" (map toString all);
    }
    // env
  );
in
shell
// {
  # The inputs of the shell as a derivation that can be built, like the attribute of nixpkgs' mkShell. Offline
  # NixOS tests use it to copy the closure into the guest's store
  inputDerivation = derivation {
    name = "${name}-inputs";
    inherit (platform) system;
    builder = "${bash}/bin/bash";
    args = [
      "-c"
      ''printf '%s\n' $paths > $out''
    ];
    paths = all;
  };
}
