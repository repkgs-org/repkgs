# Go from source, bootstrapped with go-bootstrap. cgo goes through our cc
{
  package,
  buildPkgs,
  sources,
  platform,
}:
package {
  name = "go";
  source = sources.default;
  buildDependencies = [ buildPkgs.go-bootstrap ];
  phases = [
    {
      name = "build";
      vars = { inherit (platform) cross; };
      run = ''
        export GOROOT_BOOTSTRAP=$(dirname $(core.tool go))/.. GOROOT_FINAL=$out
        export GOCACHE=$build/go-cache GOFLAGS=-trimpath
        # a GNU build-id for finish.star's debug split
        export GO_LDFLAGS="-B gobuildid"
        if test $cache = true; then export GOCACHEPROG=$(core.tool gocacheprog); fi
        # cross: make.bash builds the toolchain twice, the target's lands in bin/<os>_<arch>/
        # and pkg/tool/<os>_<arch>/, cgo parts through cc (the target's) and cc-build
        export GOOS=${platform.osNames.go} GOARCH=${platform.names.go} CC=cc
        if test $cross = true; then export CC_FOR_TARGET=cc CC=$CC_FOR_BUILD; fi
        cd src
        sh make.bash
        cd ..
        mkdir -p $out
        # pkg/obj and the bootstrap dist tool are build leftovers
        rm -rf pkg/obj pkg/bootstrap
        if test $cross = true; then
          target=${platform.osNames.go}_${platform.names.go}
          for f in bin/* pkg/tool/*; do
            case $f in */$target) ;; *) rm -rf $f ;; esac
          done
          mv bin/$target/* bin/
          rm -rf bin/$target
        fi
        cp -r bin pkg src lib misc go.env VERSION $out
        # testdata: 40MB nothing at runtime reads
        find $out/src -name testdata -prune -exec rm -rf {} +
      '';
    }
  ];
  bin = [
    "go"
    "gofmt"
  ];
  tests.version = "version";
  exports = false;
}
