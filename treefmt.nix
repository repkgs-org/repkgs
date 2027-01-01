# `nix fmt` or `nix-shell --run treefmt` formats the tree, `treefmt --ci` only checks it. Every tool comes from
# the pinned nixpkgs
{
  pkgs,
  # nix/checks.nix sets this to false, because the lint of inline phases evaluates the set. Its own check
  # `phases` runs that lint
  evaluates ? true,
}:
let
  llvm = pkgs.llvmPackages_23;
  # Must be the same version as the host that runs the files. Reads .luaurc
  luau = import ./nix/luau.nix { inherit pkgs; };
  locks = pkgs.writeShellScript "locks" ''
    PATH=${luau}/bin:$PATH exec luau-host pkgs/up/uptrack/src/main.luau normalize "$@"
  '';
  phases = pkgs.writeShellScript "phases" ''
    PATH=${luau}/bin:$PATH exec luau-host lints/phases.luau "$@"
  '';
  # statix only takes one path
  statix-each = pkgs.writeShellScript "statix-each" ''
    status=0
    for f in "$@"; do ${pkgs.statix}/bin/statix check -c ${./statix.toml} "$f" || status=1; done
    exit $status
  '';
  # ast-grep knows Nix, but needs a grammar for Luau
  sgconfig = pkgs.writeText "sgconfig.yml" (
    builtins.toJSON {
      ruleDirs = [
        "${./lints/luau}"
        "${./lints/nix}"
      ];
      customLanguages.luau = {
        libraryPath = "${pkgs.tree-sitter-grammars.tree-sitter-luau}/parser";
        extensions = [ "luau" ];
        expandoChar = "_";
      };
    }
  );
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
          "*.c"
          "*.cc"
          "*.cpp"
          "*.h"
        ];
        # libc++'s template, as cmake fills it
        excludes = [ "pkgs/ll/llvm/config_site.h" ];
      };
      # Only checks, with the nearest .clang-tidy
      cpp-tidy = {
        command = "${import ./pkgs/ji/jig/tidy.nix { inherit pkgs llvm; }}/bin/jig-tidy";
        includes = [
          "*.cc"
          "*.cpp"
        ];
      };
      shellcheck = {
        command = "${pkgs.shellcheck}/bin/shellcheck";
        # Follows the `source=` directives, from the root of the tree
        options = [ "--external-sources" ];
        includes = [
          "*.sh"
        ];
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
      # One sorted entry per line, so that additions merge as text (merge=union in .gitattributes)
      locks = {
        command = "${locks}";
        includes = [ "locks/*.toml" ];
      };
      luau = {
        command = "${pkgs.stylua}/bin/stylua";
        # Prefers `run { w "make install", dir }` over parentheses
        options = [ "--call-parentheses=None" ];
        includes = [ "*.luau" ];
      };
      luau-check = {
        command = "${luau}/bin/luau-analyze";
        options = [ "--formatter=gnu" ];
        includes = [ "*.luau" ];
      };
      # The Luau in `phases` of package.nix, and the options of the build systems
      luau-phases = pkgs.lib.mkIf evaluates {
        command = "${phases}";
        includes = [
          "pkgs/*/*/package.nix"
          "tests/builder/*/package.nix"
        ];
      };
      ast-grep = {
        command = "${pkgs.ast-grep}/bin/ast-grep";
        options = [
          "scan"
          "--config=${sgconfig}"
          "--report-style=short"
        ];
        includes = [
          "*.luau"
          "pkgs/*/*/*.nix"
        ];
      };
    };
  };
}
