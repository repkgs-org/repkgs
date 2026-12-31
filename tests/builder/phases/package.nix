# what a later phase sees of an earlier one, and the values of `vars` (pkgs/ri/rig/README.md, State and Values from Nix)
{ package }:
package {
  name = "test-phases";
  version = "1";
  source = ./src;
  phases = [
    {
      name = "change";
      run = ''
        export KEPT="a b"
        PATH=$src/extra:$PATH
        mine=1
        mkdir -p $out/share sub
        cd sub
        echo mine=$mine >$out/share/seen
        touch $out/share/a.tmp $out/share/b.tmp
        mkdir $out/share/drop
      '';
    }
    {
      name = "see";
      run = ''
        echo KEPT=$KEPT >>$out/share/seen
        case $PATH in $src/extra:*) echo "PATH is kept" >>$out/share/seen ;; esac
        test -d sub && echo "the directory is back" >>$out/share/seen
        later.note $src -- --flag "a b"
      '';
    }
    {
      name = "values";
      vars = {
        words = [
          "a b"
          "$HOME *"
          ""
        ];
        one = "it's";
        yes = true;
      };
      run = ''
        for w in $words; do echo "[$w]" >>$out/share/seen; done
        echo $one $yes >>$out/share/seen
      '';
    }
    "later.set-spec"
    "later.see-spec"
  ];
  remove = [
    "share/*.tmp"
    "share/drop"
  ];
  exports = false;
}
