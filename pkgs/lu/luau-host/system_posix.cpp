// Linux and macOS
#ifndef _WIN32

#include <dirent.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/mman.h>
#endif

#include <algorithm>
#include <cerrno>
#include <climits>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <utility>

#include "system.h"

extern char** environ;

namespace sys {

const char listSeparator = ':';
const bool isWindows = false;

[[noreturn]] static void failErrno(const string& what) { fail(what + ": " + strerror(errno)); }

#ifdef __APPLE__
static timespec modified(const struct stat& st) { return st.st_mtimespec; }
#else
static timespec modified(const struct stat& st) { return st.st_mtim; }
#endif

// Closes itself. Errors format errno before the destructor runs, because close() could change it
struct File {
  int fd = -1;
  File() = default;
  File(int fd, const string& what) : fd(fd) {
    if (fd < 0) failErrno(what);
  }
  ~File() {
    if (fd >= 0) close(fd);
  }
  File(File&& other) : fd(std::exchange(other.fd, -1)) {}
  File(const File&) = delete;
  File& operator=(File&& other) {
    std::swap(fd, other.fd);
    return *this;
  }
};
static string readAll(int fd, const string& what, size_t limit = SIZE_MAX) {
  string out;
  char buf[1 << 16];
  while (out.size() < limit) {
    ssize_t n = read(fd, buf, std::min(sizeof buf, limit - out.size()));
    if (n < 0 && errno == EINTR) continue;
    if (n < 0) failErrno(what);
    if (n == 0) break;
    out.append(buf, n);
  }
  return out;
}
static void writeAll(int fd, const string& data, const string& what) {
  for (size_t at = 0; at < data.size();) {
    ssize_t n = write(fd, data.data() + at, data.size() - at);
    if (n < 0 && errno == EINTR) continue;
    if (n < 0) failErrno(what);
    at += n;
  }
}

string slurp(const string& p, size_t limit) {
  File f(open(p.c_str(), O_RDONLY | O_CLOEXEC), "read " + p);
  return readAll(f.fd, "read " + p, limit);
}
void spill(const string& p, const string& data) {
  struct stat st;
  if (!stat(p.c_str(), &st) && S_ISREG(st.st_mode) && !(st.st_mode & S_IWUSR) &&
      chmod(p.c_str(), (st.st_mode & 07777) | S_IWUSR))
    failErrno("write " + p);
  File f(open(p.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644), "write " + p);
  writeAll(f.fd, data, "write " + p);
  if (close(std::exchange(f.fd, -1))) failErrno("write " + p);
}

Info info(const string& p, bool follow) {
  struct stat st;
  if ((follow ? stat : lstat)(p.c_str(), &st)) {
    if (errno == ENOENT || errno == ENOTDIR) return {};
    failErrno("stat " + p);
  }
  mode_t m = st.st_mode;
  Info i;
  i.kind = S_ISREG(m) ? "file" : S_ISDIR(m) ? "dir" : S_ISLNK(m) ? "link" : "other";
  i.seconds = modified(st).tv_sec;
  i.nanoseconds = modified(st).tv_nsec;
  i.size = st.st_size;
  i.executable = m & S_IXUSR;
  return i;
}
string linkTarget(const string& p) {
  char buf[PATH_MAX];
  ssize_t n = readlink(p.c_str(), buf, sizeof buf);
  if (n < 0) failErrno("readlink " + p);
  return string(buf, n);
}
vector<string> names(const string& dir) {
  std::unique_ptr<DIR, int (*)(DIR*)> d(opendir(dir.c_str()), closedir);
  if (!d) failErrno("walk " + dir);
  vector<string> out;
  errno = 0;
  while (dirent* e = readdir(d.get())) {
    string n = e->d_name;
    if (n != "." && n != "..") out.push_back(n);
  }
  if (errno) failErrno("walk " + dir);
  return out;
}
string realPath(const string& p) {
  std::unique_ptr<char, void (*)(void*)> r(realpath(p.c_str(), nullptr), free);
  if (!r) failErrno("real_path " + p);
  return r.get();
}

bool makeDir(const string& p) {
  if (!mkdir(p.c_str(), 0755)) return true;
  if (errno != EEXIST) failErrno("mkdir " + p);
  return false;
}
void makeLink(const string& target, const string& p, bool) {
  if (unlink(p.c_str()) && errno != ENOENT) failErrno("link " + p);
  if (symlink(target.c_str(), p.c_str())) failErrno("link " + p);
}
void copyFile(const string& from, const string& to) {
  File in(open(from.c_str(), O_RDONLY | O_CLOEXEC), "copy " + from);
  struct stat st;
  if (fstat(in.fd, &st)) failErrno("copy " + from);
  mode_t mode = (st.st_mode & 0777) | S_IWUSR;
  File out(open(to.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, mode), "copy " + to);
#ifdef __linux__
  ssize_t n;
  while ((n = copy_file_range(in.fd, nullptr, out.fd, nullptr, 1 << 30, 0)) > 0) {
  }
  // Not all file systems support it, and some report 0 for files that they generate
  if (n < 0 && errno != EXDEV && errno != EINVAL && errno != EOPNOTSUPP && errno != ENOSYS) failErrno("copy " + to);
#endif
  writeAll(out.fd, readAll(in.fd, "copy " + from), "copy " + to);
  if (fchmod(out.fd, mode)) failErrno("copy " + to);
  if (close(std::exchange(out.fd, -1))) failErrno("copy " + to);
}
void copyAttributes(const string& from, const string& to) {
  struct stat st;
  if (lstat(from.c_str(), &st)) failErrno("stat " + from);
  if (S_ISDIR(st.st_mode) && chmod(to.c_str(), (st.st_mode & 07777) | S_IRWXU)) failErrno("copy " + to);
  timespec times[2] = {modified(st), modified(st)};
  if (utimensat(AT_FDCWD, to.c_str(), times, AT_SYMLINK_NOFOLLOW)) failErrno("copy " + to);
}
bool rename(const string& from, const string& to) {
  if (!::rename(from.c_str(), to.c_str())) return true;
  if (errno != EXDEV) failErrno("move " + from + " to " + to);
  return false;
}
void removeOne(const string& p) {
  if (::remove(p.c_str())) failErrno("remove " + p);
}
void touch(const string& p, int64_t seconds, long nanoseconds) {
  timespec t = {(time_t)seconds, nanoseconds}, ts[2] = {t, t};
  if (utimensat(AT_FDCWD, p.c_str(), ts, 0)) failErrno("touch " + p);
}

static void addMode(const string& p, bool all) {
  struct stat st;
  if (stat(p.c_str(), &st)) failErrno("stat " + p);
  mode_t old = st.st_mode & 07777, now = old | (all ? 0111 : 0600);
  if (S_ISDIR(st.st_mode)) now |= 0100;
  if (now != old && chmod(p.c_str(), now)) failErrno("chmod " + p);
}
void makeWritable(const string& p) { addMode(p, false); }
void makeExecutable(const string& p) { addMode(p, true); }

// --- Programs

bool NameOrder::operator()(const string& a, const string& b) const { return a < b; }
bool isAbsolute(const string& p) { return !p.empty() && p[0] == '/'; }
string programFile(const string& p) {
  struct stat st;
  return !access(p.c_str(), X_OK) && !stat(p.c_str(), &st) && !S_ISDIR(st.st_mode) ? p : "";
}

// A temporary file without a name. Unlike with pipes, nobody has to read while the program still writes
static File memory(const string& data = "") {
#ifdef __linux__
  File f(memfd_create("host", MFD_CLOEXEC), "memfd");
#else
  const char* dir = getenv("TMPDIR");
  string name = string(dir && *dir ? dir : "/tmp") + "/host-XXXXXX";
  File f(mkostemp(name.data(), O_CLOEXEC), "temporary file " + name);
  unlink(name.c_str());
#endif
  writeAll(f.fd, data, "temporary file");
  if (lseek(f.fd, 0, SEEK_SET)) failErrno("temporary file");
  return f;
}
static string contents(const File& f) {
  if (lseek(f.fd, 0, SEEK_SET)) failErrno("temporary file");
  return readAll(f.fd, "temporary file");
}
static void makePipe(File& reader, File& writer) {
  int ends[2];
#ifdef __linux__
  if (pipe2(ends, O_CLOEXEC)) failErrno("pipe");
#else
  // Another thread can start a program before the fcntl. POSIX_SPAWN_CLOEXEC_DEFAULT keeps the pipe from it
  if (pipe(ends)) failErrno("pipe");
  for (int fd : ends) fcntl(fd, F_SETFD, FD_CLOEXEC);
#endif
  reader = File(ends[0], "pipe");
  writer = File(ends[1], "pipe");
}

// envp and argv for exec. The pointers are only valid as long as `words`
static vector<string> assignments(const Environment& env) {
  vector<string> out;
  for (auto& [k, v] : env) out.push_back(k + "=" + v);
  return out;
}
static vector<char*> pointers(const vector<string>& words) {
  vector<char*> out;
  for (auto& w : words) out.push_back(const_cast<char*>(w.c_str()));
  out.push_back(nullptr);
  return out;
}

// Waits for its program, also when an error ends execute()
struct Process {
  pid_t pid = 0;  // 0 when it did not start
  explicit Process(pid_t pid) : pid(pid) {}
  Process(Process&& other) : pid(std::exchange(other.pid, 0)) {}
  ~Process() { wait(); }
  int wait() {
    if (!pid) return 127;
    int st;
    pid_t p = std::exchange(pid, 0), done;
    while ((done = waitpid(p, &st, 0)) < 0 && errno == EINTR) {
    }
    if (done < 0) return 127;
    return WIFSIGNALED(st) ? 128 + WTERMSIG(st) : WEXITSTATUS(st);
  }
};

// What posix_spawn does before it runs the program
struct Setup {
  posix_spawn_file_actions_t files;
  posix_spawnattr_t attributes;
  int error;
  Setup() {
    error = posix_spawn_file_actions_init(&files);
    if (error) fail(string("start: ") + strerror(error));
    error = posix_spawnattr_init(&attributes);
#ifdef __APPLE__
    add(posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT));
#endif
  }
  ~Setup() {
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&attributes);
  }
  Setup(const Setup&) = delete;
  void add(int e) { error = error ? error : e; }
  void use(int fd, int as) { add(posix_spawn_file_actions_adddup2(&files, fd, as)); }
};

// Returns the process, or 0 and the error
static pid_t spawn(const vector<string>& words, const Environment& env, const string& cwd, int in, int out, int err,
                   string& error) {
  string program = find(words[0], env, cwd);
  Setup setup;
  setup.use(in, 0);
  setup.use(out, 1);
  setup.use(err, 2);
  setup.add(posix_spawn_file_actions_addchdir_np(&setup.files, cwd.c_str()));
  if (program.empty()) setup.add(ENOENT);
  vector<string> vars = assignments(env);
  pid_t pid = 0;
  if (!setup.error)
    setup.add(posix_spawn(&pid, program.c_str(), &setup.files, &setup.attributes, pointers(words).data(),
                          pointers(vars).data()));
  if (!setup.error) return pid;
  error = strerror(setup.error);
  return 0;
}

Result execute(const Call& c, bool keepOut, bool keepErr) {
  // Before the files: these close first, and then the programs come to an end
  vector<Process> processes;
  processes.reserve(c.stages.size());
  vector<string> errors;
  File in = c.in.empty() ? File(open("/dev/null", O_RDONLY | O_CLOEXEC), "read /dev/null") : memory(c.in);
  File out, err;
  if (!c.out.empty()) {
    out = File(open(c.out.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644), "write " + c.out);
    keepOut = false;
  } else if (keepOut) {
    out = memory();
  }
  if (keepErr) err = memory();

  for (auto& words : c.stages) {
    File next, writer;
    bool last = &words == &c.stages.back();
    if (!last) makePipe(next, writer);
    string error;
    processes.emplace_back(spawn(words, c.env, c.cwd, in.fd,
                                 !last        ? writer.fd
                                 : out.fd < 0 ? 1
                                              : out.fd,
                                 keepErr ? err.fd : 2, error));
    errors.push_back(error.empty() ? "" : words[0] + ": " + error + "\n");
    in = std::move(next);
  }
  in = File();

  vector<int> codes;
  for (auto& p : processes) codes.push_back(p.wait());
  Result r;
  r.code = exitCode(codes);
  if (keepOut) r.out = contents(out);
  if (keepErr) r.err = contents(err);
  for (auto& e : errors) r.err += e;
  return r;
}

void replaceBy(const vector<string>& words, const Environment& env, const string& cwd) {
  string program = find(words[0], env, cwd);
  if (program.empty()) fail(words[0] + ": not on PATH");
  if (chdir(cwd.c_str())) failErrno("cd " + cwd);
  vector<string> vars = assignments(env);
  execve(program.c_str(), pointers(words).data(), pointers(vars).data());
  failErrno(program);
}

vector<string> start(int argc, char** argv) {
  signal(SIGPIPE, SIG_DFL);
  return vector<string>(argv, argv + argc);
}
Environment environment() {
  Environment env;
  for (char** e = environ; *e; e++)
    if (const char* eq = strchr(*e, '=')) env[string(*e, size_t(eq - *e))] = eq + 1;
  return env;
}

}  // namespace sys

#endif
