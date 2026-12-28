# a program for another cpu is a command that failed
printf '\177ELF\002\001\001\000\000\000' >prog
chmod +x prog
./prog || echo failed
if ./prog; then echo yes; else echo no; fi
