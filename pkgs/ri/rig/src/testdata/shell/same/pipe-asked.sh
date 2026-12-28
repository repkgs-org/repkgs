if true | if true; then false && true; fi; then echo yes; else echo no; fi
true | if true; then false && true; fi || echo failed
true | if false; then echo n; fi
echo end
