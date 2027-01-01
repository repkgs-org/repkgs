// rtld-audit(7) module that reports failed dlopen calls. The dynamic loader calls la_objsearch for every name
// it looks up and la_objopen for every object it maps. If a soname is searched but nothing is opened before the
// next search or exit, the dlopen failed, and the name goes to $DLAUDIT_OUT as "<name>\n". Names with a slash
// (gconv modules, plugins) are ignored, because those fail loudly on their own. So are libraries that glibc
// loads optionally (nss, libidn2, libgcc_s for unwinding).
//
// The module is loaded into its own namespace before libc is fully initialised, and it runs under the loader's
// lock. So it must not allocate, throw or use iostreams, and only uses fixed buffers and raw syscalls.
// -nostdlib++ keeps libc++ out of the audited process
#include <dlfcn.h>
#include <fcntl.h>
#include <link.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdlib>
#include <string_view>

namespace {

constexpr std::array<std::string_view, 4> kGlibcOwn{"libnss_", "libnsl", "libidn2", "libgcc_s.so"};
constexpr size_t kMaxName = 255;

// All state is global, because there is one loader and its lock serialises the callbacks
struct State {
  int out = -1;
  std::array<char, kMaxName + 1> pending{};  // soname that was searched but not opened yet, plus '\n'
  size_t pending_len = 0;
};
State g_state;  // NOLINT(cppcoreguidelines-avoid-non-const-global-variables)

auto Ignored(std::string_view name) -> bool {
  return name.contains('/') || name.size() > kMaxName ||
         std::ranges::any_of(kGlibcOwn, [&](std::string_view own) -> bool { return name.starts_with(own); });
}

void Flush() {
  if (g_state.pending_len > 0 && g_state.out >= 0) {
    // Ignored() guarantees pending_len <= kMaxName. at() would link libc++'s verbose_abort
    g_state.pending[g_state.pending_len] = '\n';  // NOLINT(*-avoid-unchecked-container-access,*-constant-array-index)
    // A short write only loses one line of a build that fails anyway
    static_cast<void>(::write(g_state.out, g_state.pending.data(), g_state.pending_len + 1));
  }
  g_state.pending_len = 0;
}

auto Pending() -> std::string_view { return {g_state.pending.data(), g_state.pending_len}; }

}  // namespace

// NOLINTBEGIN(readability-identifier-naming): names fixed by rtld-audit(7)
extern "C" {

auto la_version(unsigned version) -> unsigned {
  if (const char* path = std::getenv("DLAUDIT_OUT")) {  // NOLINT(concurrency-mt-unsafe): loader init, single thread
    constexpr mode_t kMode = 0644;
    // NOLINTNEXTLINE(cppcoreguidelines-pro-type-vararg): open(2)
    g_state.out = ::open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, kMode);
  }
  return version;
}

// LA_SER_ORIG passes the name as given to dlopen or in DT_NEEDED. Other flags are attempts to find the same
// name in a directory
auto la_objsearch(const char* name, uintptr_t* /*cookie*/, unsigned flag) -> char* {
  if (flag == LA_SER_ORIG) {
    Flush();
    const std::string_view wanted(name);
    if (!Ignored(wanted)) {
      std::ranges::copy(wanted, g_state.pending.begin());
      g_state.pending_len = wanted.size();
    }
  }
  return const_cast<char*>(name);  // NOLINT(cppcoreguidelines-pro-type-const-cast): the interface's signature
}

// Accepts the soname itself or a longer version of it (libfoo.so -> libfoo.so.1)
// NOLINTNEXTLINE(misc-const-correctness): the rtld-audit(7) signature
auto la_objopen(struct link_map* map, Lmid_t /*lmid*/, uintptr_t* /*cookie*/) -> unsigned {
  std::string_view opened(map->l_name);
  if (const size_t slash = opened.rfind('/'); slash != std::string_view::npos) {
    opened.remove_prefix(slash + 1);
  }
  if (g_state.pending_len > 0 && opened.starts_with(Pending())) {
    g_state.pending_len = 0;
  }
  return 0;
}

// Program start is over. A missing DT_NEEDED library would already have failed loudly
void la_preinit(uintptr_t* /*cookie*/) { Flush(); }

[[gnu::destructor]] void dlaudit_fini() { Flush(); }
}
// NOLINTEND(readability-identifier-naming)
