#!/bin/sh
# A static curl for nix/sources.nix: it fetches the sources of everything else, so it is built from the seed and
# bootstrap/static.sh alone. HTTPS with mbedtls, proxies and redirects, and nothing more.
# The derivation (bootstrap/default.nix) sets the names in lower case
# shellcheck disable=SC2154
# shellcheck source=bootstrap/compile.sh
. "$compile"

unpack "$mbedtls" mbedtls
unpack "$curl" curl

cd mbedtls
mkdir -p "$top/tls/lib"
cp -r include "$top/tls/include"
printf '%s\n' library/*.c 3rdparty/everest/library/everest.c 3rdparty/everest/library/x25519.c \
  3rdparty/everest/library/Hacl_Curve25519_joined.c 3rdparty/p256-m/p256-m_driver_entrypoints.c 3rdparty/p256-m/p256-m/p256-m.c |
  compile "$static/bin/cc" "$top/tls/lib/libmbedcrypto.a" -O2 -Iinclude -Ilibrary -I3rdparty/everest/include \
    -I3rdparty/everest/include/everest -I3rdparty/everest/include/everest/kremlib -I3rdparty/p256-m -I3rdparty/p256-m/p256-m
# configure looks for three libraries, one has it all
for l in mbedtls mbedx509; do llvm-ar rcsD "$top/tls/lib/lib$l.a"; done

cd "$top/curl"
off='docs manual shared ares cookies doh ntlm aws tls-srp unix-sockets mime netrc alt-svc hsts websockets progress-meter
  dict file ftp gopher imap ipfs mqtt pop3 rtsp smb smtp telnet tftp ldap bearer-auth negotiate-auth digest-auth kerberos-auth'
without='zlib brotli zstd libpsl libidn2 nghttp2 nghttp3 ngtcp2 libssh2 libssh librtmp libgsasl ca-bundle ca-path'
# shellcheck disable=SC2046,SC2086
{
  sh ./configure --prefix="$out" --with-mbedtls="$top/tls" CC="$static/bin/cc" AR=llvm-ar RANLIB=llvm-ranlib NM=llvm-nm \
    CONFIG_SHELL="$seed/bin/sh" SHELL="$seed/bin/sh" $(printf -- '--disable-%s ' $off) $(printf -- '--without-%s ' $without) &&
    make -j "$jobs" SHELL="$seed/bin/sh"
} >log 2>&1 || {
  tail -n 60 log
  exit 1
}
mkdir -p "$out/bin"
llvm-strip -o "$out/bin/curl" src/curl
"$out/bin/curl" --version
"$out/bin/curl" --version | grep -q "https"
