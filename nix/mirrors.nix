# Alternative hosts for downloads, by URL prefix. The fetcher tries them in order, sources.toml only has the
# canonical URL
{
  "https://ftp.gnu.org/gnu/" = [
    "https://ftpmirror.gnu.org/"
    "https://mirrors.kernel.org/gnu/"
  ];
  "https://ftpmirror.gnu.org/" = [
    "https://ftp.gnu.org/gnu/"
    "https://mirrors.kernel.org/gnu/"
  ];
  "https://download.savannah.gnu.org/releases/" = [
    "https://download-mirror.savannah.gnu.org/releases/"
  ];
  "https://download.savannah.nongnu.org/releases/" = [
    "https://download-mirror.savannah.gnu.org/releases/"
  ];
  "https://www.kernel.org/pub/" = [ "https://mirrors.edge.kernel.org/pub/" ];
  "https://cdn.kernel.org/pub/" = [ "https://mirrors.edge.kernel.org/pub/" ];
  "https://sourceware.org/pub/" = [ "https://mirrors.kernel.org/sourceware/" ];
}
