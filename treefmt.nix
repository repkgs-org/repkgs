# `nix fmt` or `nix-shell --run treefmt` formats, `treefmt --ci` is the check. Built with nixpkgs'
# `treefmt.withConfig` so every tool is pinned here and shell.nix only carries the wrapper.
{
  pkgs,
}:
let
  rig = import ./nix/rig.nix { inherit pkgs; };
  llvm = pkgs.llvmPackages_23;
  # statix checks one path per call
  statix-each = pkgs.writeShellScript "statix-each" ''
    status=0
    for f in "$@"; do ${pkgs.statix}/bin/statix check -c ${./statix.toml} "$f" || status=1; done
    exit $status
  '';
  # ast-grep with the rules for nix in lints/nix/
  sgconfig = pkgs.writeText "sgconfig.yml" (builtins.toJSON { ruleDirs = [ "${./lints/nix}" ]; });
  starFiles = [
    "*.star"
    "tools/repkgs/repkgs"
    "tools/target-test"
  ];
in
pkgs.treefmt.withConfig {
  settings = {
    global.excludes = [
      "flake.lock"
      "pkgs/ll/llvm/*.txt"
      "result*"
      "**/lock.json"
    ];
    formatter = {
      nix = {
        command = "${pkgs.nixfmt-rs}/bin/nixfmt";
        includes = [ "*.nix" ];
      };
      nix-statix = {
        command = "${statix-each}";
        includes = [ "*.nix" ];
      };
      nix-deadnix = {
        command = "${pkgs.deadnix}/bin/deadnix";
        options = [
          "--fail"
          "--edit"
        ];
        includes = [ "*.nix" ];
      };
      go = {
        command = "${pkgs.go}/bin/gofmt";
        options = [ "-w" ];
        includes = [ "pkgs/*/*/src/*.go" ];
      };
      cpp = {
        command = "${llvm.clang-tools}/bin/clang-format";
        options = [ "-i" ];
        includes = [
          "pkgs/*/*/src/*.cc"
          "pkgs/*/*/src/*.h"
          "pkgs/*/*/src/*.c"
        ];
      };
      # check only: clang-tidy with /.clang-tidy, warnings are errors
      cpp-tidy = {
        command = "${import ./pkgs/ji/jig/tidy.nix { inherit pkgs llvm; }}/bin/jig-tidy";
        includes = [ "pkgs/*/*/src/*.cc" ];
      };
      # no -lint=fix: it removes a load that only shell text uses
      starlark = {
        command = "${pkgs.buildifier}/bin/buildifier";
        options = [
          "-mode=fix"
          "-lint=off"
        ];
        includes = starFiles;
      };
      # check only: wrong syntax and wrong names, also in shell text
      starlark-names = {
        command = "${rig}/bin/rig";
        options = [
          "--path"
          "builder"
          "--path"
          "tests/builder/lib"
          "--path"
          "pkgs/up/uptrack/src"
          "check"
        ];
        includes = starFiles;
      };
      python = {
        command = "${pkgs.ruff}/bin/ruff";
        options = [ "format" ];
        includes = [ "*.py" ];
      };
      python-lint = {
        command = "${pkgs.ruff}/bin/ruff";
        options = [
          "check"
          "--fix"
        ];
        includes = [ "*.py" ];
      };
      toml = {
        command = "${pkgs.taplo}/bin/taplo";
        options = [ "format" ];
        includes = [ "*.toml" ];
        excludes = [ "locks/*.toml" ];
      };
      # one entry per line, sorted, so additions merge textually (.gitattributes merge=union)
      locks = {
        command = "${rig}/bin/rig";
        options = [
          "tool"
          "pkgs/up/uptrack/src/locks.star"
        ];
        includes = [ "locks/*.toml" ];
      };
      nix-ast-grep = {
        command = "${pkgs.ast-grep}/bin/ast-grep";
        options = [
          "scan"
          "--config=${sgconfig}"
          "--report-style=short"
        ];
        includes = [ "pkgs/*/*/*.nix" ];
      };
    };
  };
}
