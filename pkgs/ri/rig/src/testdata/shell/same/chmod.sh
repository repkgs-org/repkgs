umask=x
mkdir -p d/e; touch d/f d/x d/e/g; chmod 755 d/x
chmod 600 d/f; ls -l d/f | cut -c1-10
for m in u+x go-rwx a+rX u=rw,go=r +x a-x g+w,o=g o+r u+rwx,g-w,o-r a-st 1777 a-t u=rwx,g=rx,o= 0750 640; do
  case "$m" in *=g) continue=1 ;; *) chmod "$m" d/x; ls -l d/x | cut -c1-10 ;; esac
done
chmod -R u+w,go-w d; chmod -R a-w d; ls -lR d | grep -v ^total | cut -c1-10; chmod -R u+w d
ln -s f d/l; chmod 611 d/l; ls -l d/f | cut -c1-10
chmod 755 d/f d/x; ls -ld d/f d/x | cut -c1-10
chmod 700 d; ls -ld d | cut -c1-10
