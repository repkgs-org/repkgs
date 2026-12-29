# a comment
   # another; with 'quote
if true; then :; fi; if true
then # comment
  : # x
fi
true &&
  # comment after
  show 1 |
  cat
for i in 1 2; do case "$i" in 1) show one;; 2) show two;; esac; done | sort
if true; then if false; then :; else for i in a; do show "$i"; done; fi; fi
x=1;y=2;show "$x$y"
show if then fi for do done case esac in { } while
show a;show b;
show "a$(if true; then show "x)"; fi)b"
show $(case a in (a) show paren;; esac)
show "$(show a # comment )
)"
