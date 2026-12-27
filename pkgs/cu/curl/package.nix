{
  package,
  pkgs,
  buildPkgs,
  platform,
  when,
  on,
}:
let
  windows = platform.os == "windows";
  # the compiler as curl-config names it: on a Windows host it may be a Windows program, cc.exe
  ccName = if windows then ''cc(\\.exe)?'' else "cc";
  # Windows' own TLS, as Git for Windows uses, for the msvc ABI: no OpenSSL, nor perl to build it
  schannel = windows && platform.abi == "msvc";
in
package {
  name = "curl";
  uses = [ "cmake" ];
  cmake.tool = buildPkgs.cmake-bootstrap; # cmake links this
  cmake.defs = {
    CURL_USE_OPENSSL = !schannel;
    CURL_USE_SCHANNEL = when schannel true;
    CURL_USE_LIBPSL = false;
    CURL_USE_LIBSSH2 = false;
    BUILD_LIBCURL_DOCS = false;
    BUILD_MISC_DOCS = false;
    ENABLE_CURL_MANUAL = false;
    # on windows the system certificate store; a bundle path, even absent, fails every handshake
    CURL_CA_NATIVE = when windows true;
    CURL_CA_BUNDLE = if windows then "none" else "/etc/ssl/certs/ca-certificates.crt";
    CURL_CA_PATH = if windows then "none" else "/etc/ssl/certs";
    CURL_CA_SEARCH_SAFE = true;
  };
  tests.run = false; # needs perl + python impacket + minutes
  phases.after."cmake.install" = [
    {
      # `curl-config --cc` would echo the build compiler's store path
      name = "curl-config";
      run = ''
        let f = $"($c.out)/bin/curl-config"
        let text = (open --raw $f | str replace -r "echo '[^']*/bin/${ccName}'" "echo 'cc'")
        $text | save -f $f
      '';
    }
  ]
  # for MSVC the import library is libcurl_imp.lib, but the .pc says -lcurl
  ++ on (platform.abi == "msvc") [
    {
      name = "msvc-pc-libs";
      run = ''
        let f = $"($c.out)/lib/pkgconfig/libcurl.pc"
        open --raw $f | str replace -r '-lcurl\b' '-llibcurl_imp' | save -f $f
      '';
    }
  ];
  dependencies = on (!schannel) [ pkgs.openssl ] ++ [
    pkgs.zlib
    pkgs.zstd
  ];
  buildDependencies = on (!schannel) [ buildPkgs.perl ];
}
