# The builder of build.nix. Runs in an empty directory, with shell builtins, $bsdtar and go only.
set -eu
top=$PWD
# the Go archive has file names in UTF-8, and a glibc bsdtar stops on them in the C locale
export LC_ALL=C.UTF-8

if [ -z "$goroot" ]; then
  # go/test is a third of the files, and no build reads it
  "$bsdtar" -xf "$goArchive" --exclude go/test --no-same-owner
  goroot=$top/go
fi

# proxy/<module>/@v/<version>.{mod,zip}, links to the downloads
printf '%s\n' "$proxy" >proxy.mtree
"$bsdtar" -xf proxy.mtree

export HOME="$top" GOROOT="$goroot" GOPATH="$top/gopath" GOCACHE="$top/cache" GOTMPDIR="$top"
export GOENV=off GOTOOLCHAIN=local GOTELEMETRY=off GOWORK=off
# go.sum checks each module. GOSUMDB would ask the internet about it
export GOPROXY="file://$top/proxy" GOSUMDB=off GOFLAGS=-mod=readonly
export CGO_ENABLED=0

cd "$source"
"$goroot/bin/go" build -trimpath -buildvcs=false -ldflags '-s -w' -o "$out/bin/rig" .
