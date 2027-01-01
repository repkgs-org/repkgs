# The devEnv of cpython.project, whose bin/python3 imports the checkout at $REPKGS_PROJECT
{ pkgs }: (pkgs.cpython.project { src = ./src; }).devEnv
