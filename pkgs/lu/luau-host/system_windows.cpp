#ifdef _WIN32

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#define UNICODE
#define _UNICODE
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
// after windows.h
#include <fcntl.h>
#include <io.h>
#include <shellapi.h>
#include <winioctl.h>

#include <algorithm>
#include <cctype>
#include <climits>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <utility>

#include "system.h"

namespace sys {

const char listSeparator = ';';
const bool isWindows = true;

using std::wstring;

[[noreturn]] static void failLast(const string& what);

static wstring wide(const string& s) {
  if (s.empty()) return L"";
  if (s.size() > INT_MAX) fail("text too long for Windows");
  int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s.data(), s.size(), nullptr, 0);
  if (!n) failLast("no UTF-8: " + s);
  wstring out(n, 0);
  MultiByteToWideChar(CP_UTF8, 0, s.data(), s.size(), out.data(), n);
  return out;
}
static string narrow(const wchar_t* s, size_t size) {
  if (!size) return "";
  if (size > INT_MAX) fail("text too long for Windows");
  int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, s, size, nullptr, 0, nullptr, nullptr);
  if (!n) failLast("a name is no valid UTF-16");
  string out(n, 0);
  WideCharToMultiByte(CP_UTF8, 0, s, size, out.data(), n, nullptr, nullptr);
  return out;
}
static string narrow(const wstring& s) { return narrow(s.data(), s.size()); }

static string message(DWORD error) {
  wchar_t text[512];
  DWORD n =
      FormatMessageW(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, nullptr, error, 0, text, 512, nullptr);
  while (n && iswspace(text[n - 1])) n--;
  return n ? narrow(text, n) : "error " + std::to_string(error);
}
[[noreturn]] static void failLast(const string& what) {
  string why = message(GetLastError());
  fail(what + ": " + why);
}

static string slashes(string s) {
  std::replace(s.begin(), s.end(), '\\', '/');
  return s;
}
static wstring backslashes(const string& s) {
  wstring out = wide(s);
  std::replace(out.begin(), out.end(), L'/', L'\\');
  return out;
}
static bool hasDrive(const string& p) { return p.size() > 1 && isalpha((unsigned char)p[0]) && p[1] == ':'; }
bool isAbsolute(const string& p) { return hasDrive(p) && p.size() > 2 && (p[2] == '/' || p[2] == '\\'); }
// The prefix lifts the limit of 260 characters, and lets files have names such as "aux.c", but Windows then
// takes "..", "." and "//" literally
static wstring native(const string& p) {
  // It would write to a hidden stream of the file "a" instead of "a:b"
  if (p.find(':', hasDrive(p) ? 2 : 0) != string::npos) fail(p + ": Windows has no ':' in names");
  wstring path = backslashes(p);
  bool plain = isAbsolute(p);
  for (auto part : {L"\\\\", L"\\.\\", L"\\..\\"}) plain = plain && (path + L'\\').find(part, 2) == wstring::npos;
  if (!plain) {
    wchar_t* name;
    wstring full(32768, 0);
    DWORD n = GetFullPathNameW(path.c_str(), full.size(), full.data(), &name);
    if (!n || n >= full.size()) failLast(p);
    path = full.substr(0, n);
  }
  // \\server\share
  if (!path.compare(0, 2, L"\\\\")) return L"\\\\?\\UNC" + path.substr(1);
  return L"\\\\?\\" + path;
}
static string withoutPrefix(const wstring& p) {
  if (!p.compare(0, 8, L"\\\\?\\UNC\\")) fail(narrow(p) + ": is on another computer, which paths cannot say");
  return slashes(narrow(p.compare(0, 4, L"\\\\?\\") ? p : p.substr(4)));
}

// Closes itself
struct Handle {
  HANDLE h = nullptr;
  Handle() = default;
  Handle(HANDLE h, const string& what) : h(h) {
    if (h == INVALID_HANDLE_VALUE || !h) failLast(what);
  }
  ~Handle() {
    if (h) CloseHandle(h);
  }
  Handle(Handle&& other) : h(std::exchange(other.h, nullptr)) {}
  Handle(const Handle&) = delete;
  Handle& operator=(Handle&& other) {
    std::swap(h, other.h);
    return *this;
  }
};
static const DWORD shareAll = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;

static string readAll(HANDLE h, const string& what, size_t limit = SIZE_MAX) {
  string out;
  char buf[1 << 16];
  while (out.size() < limit) {
    DWORD n = 0;
    if (!ReadFile(h, buf, std::min(sizeof buf, limit - out.size()), &n, nullptr)) failLast(what);
    if (!n) break;
    out.append(buf, n);
  }
  return out;
}
static void writeAll(HANDLE h, const string& data, const string& what) {
  for (size_t at = 0; at < data.size();) {
    DWORD n = 0;
    if (!WriteFile(h, data.data() + at, std::min<size_t>(data.size() - at, 1 << 30), &n, nullptr)) failLast(what);
    at += n;
  }
}

// --- Files

// Virus scanners and the search index open new files for a moment, which stops others from changing them
template <class F>
static bool persistent(F f) {
  for (DWORD pause = 10;; pause *= 2) {
    if (f()) return true;
    DWORD e = GetLastError();
    bool busy = e == ERROR_SHARING_VIOLATION || e == ERROR_ACCESS_DENIED || e == ERROR_DIR_NOT_EMPTY;
    if (!busy || pause > 640) return false;
    Sleep(pause);
  }
}

static bool missing() {
  DWORD e = GetLastError();
  return e == ERROR_FILE_NOT_FOUND || e == ERROR_PATH_NOT_FOUND;
}
static void readOnly(const string& p, bool on) {
  wstring file = native(p);
  DWORD a = GetFileAttributesW(file.c_str());
  if (a == INVALID_FILE_ATTRIBUTES) failLast("attributes of " + p);
  DWORD now = on ? a | FILE_ATTRIBUTE_READONLY : a & ~FILE_ATTRIBUTE_READONLY;
  if (now != a && !SetFileAttributesW(file.c_str(), now ? now : FILE_ATTRIBUTE_NORMAL)) failLast("attributes of " + p);
}

string slurp(const string& p, size_t limit) {
  Handle f(CreateFileW(native(p).c_str(), GENERIC_READ, shareAll, nullptr, OPEN_EXISTING, 0, nullptr), "read " + p);
  return readAll(f.h, "read " + p, limit);
}
void spill(const string& p, const string& data) {
  if (info(p, true).is("file")) readOnly(realPath(p), false);
  // CREATE_ALWAYS would refuse hidden files
  Handle f(CreateFileW(native(p).c_str(), GENERIC_WRITE, shareAll, nullptr, OPEN_ALWAYS, 0, nullptr), "write " + p);
  if (!SetEndOfFile(f.h)) failLast("write " + p);
  writeAll(f.h, data, "write " + p);
}

static bool endsWith(const string& p, const char* extension) {
  size_t n = strlen(extension);
  return p.size() > n && !_stricmp(p.c_str() + p.size() - n, extension);
}
static const char* const programExtensions[] = {".exe", ".com", ".bat", ".cmd"};

// A FILETIME counts 100 ns since 1601
static const int64_t epoch = 11644473600, perSecond = 10000000;

Info info(const string& p, bool follow) {
  DWORD flags = FILE_FLAG_BACKUP_SEMANTICS | (follow ? 0 : FILE_FLAG_OPEN_REPARSE_POINT);
  HANDLE h = CreateFileW(native(p).c_str(), FILE_READ_ATTRIBUTES, shareAll, nullptr, OPEN_EXISTING, flags, nullptr);
  if (h == INVALID_HANDLE_VALUE) {
    if (missing()) return {};
    failLast("stat " + p);
  }
  Handle f(h, p);
  BY_HANDLE_FILE_INFORMATION st;
  if (!GetFileInformationByHandle(f.h, &st)) failLast("stat " + p);
  Info i;
  bool link = false;
  if (!follow && st.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
    FILE_ATTRIBUTE_TAG_INFO tag;
    if (!GetFileInformationByHandleEx(f.h, FileAttributeTagInfo, &tag, sizeof tag)) failLast("stat " + p);
    link = tag.ReparseTag == IO_REPARSE_TAG_SYMLINK || tag.ReparseTag == IO_REPARSE_TAG_MOUNT_POINT;
  }
  i.kind = link ? "link" : st.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY ? "dir" : "file";
  int64_t ticks = int64_t(st.ftLastWriteTime.dwHighDateTime) << 32 | st.ftLastWriteTime.dwLowDateTime;
  i.seconds = ticks / perSecond - epoch;
  i.nanoseconds = ticks % perSecond * 100;
  i.size = double(uint64_t(st.nFileSizeHigh) << 32 | st.nFileSizeLow);
  for (auto e : programExtensions) i.executable |= i.is("file") && endsWith(p, e);
  return i;
}

// The parts of REPARSE_DATA_BUFFER, which only the driver kit declares
struct Reparse {
  ULONG tag;
  USHORT size, reserved;
  USHORT substituteOffset, substituteSize, printOffset, printSize;
};
string linkTarget(const string& p) {
  Handle f(CreateFileW(native(p).c_str(), 0, shareAll, nullptr, OPEN_EXISTING,
                       FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS, nullptr),
           "readlink " + p);
  vector<char> data(MAXIMUM_REPARSE_DATA_BUFFER_SIZE);
  DWORD n;
  if (!DeviceIoControl(f.h, FSCTL_GET_REPARSE_POINT, nullptr, 0, data.data(), data.size(), &n, nullptr))
    failLast("readlink " + p);
  Reparse header;
  if (n < sizeof header) fail("readlink " + p + ": broken link");
  memcpy(&header, data.data(), sizeof header);
  // A symlink has a field with flags before its names
  bool symlink = header.tag == IO_REPARSE_TAG_SYMLINK, print = header.printSize > 0;
  if (!symlink && header.tag != IO_REPARSE_TAG_MOUNT_POINT) fail("readlink " + p + ": no link");
  size_t at = sizeof header + (symlink ? sizeof(ULONG) : 0) + (print ? header.printOffset : header.substituteOffset);
  size_t size = print ? header.printSize : header.substituteSize;
  if (at + size > n) fail("readlink " + p + ": broken link");
  wstring target(size / sizeof(wchar_t), 0);
  memcpy(target.data(), data.data() + at, target.size() * sizeof(wchar_t));
  if (!target.compare(0, 4, L"\\??\\")) target.erase(0, 4);
  return withoutPrefix(target);
}

vector<string> names(const string& dir) {
  WIN32_FIND_DATAW e;
  HANDLE h = FindFirstFileW((native(dir) + L"\\*").c_str(), &e);
  if (h == INVALID_HANDLE_VALUE) failLast("walk " + dir);
  std::unique_ptr<void, BOOL(WINAPI*)(HANDLE)> search(h, FindClose);
  vector<string> out;
  do {
    string n = narrow(e.cFileName);
    if (n != "." && n != "..") out.push_back(n);
  } while (FindNextFileW(h, &e));
  if (GetLastError() != ERROR_NO_MORE_FILES) failLast("walk " + dir);
  return out;
}

string realPath(const string& p) {
  Handle f(CreateFileW(native(p).c_str(), 0, shareAll, nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr),
           "real_path " + p);
  wstring out(32768, 0);
  DWORD n = GetFinalPathNameByHandleW(f.h, out.data(), out.size(), FILE_NAME_NORMALIZED);
  if (!n || n >= out.size()) failLast("real_path " + p);
  out.resize(n);
  return withoutPrefix(out);
}

bool makeDir(const string& p) {
  if (CreateDirectoryW(native(p).c_str(), nullptr)) return true;
  if (GetLastError() != ERROR_ALREADY_EXISTS) failLast("mkdir " + p);
  return false;
}
void makeLink(const string& target, const string& p, bool toDir) {
  if (info(p, false).kind) removeOne(p);
  DWORD flags = SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE | (toDir ? SYMBOLIC_LINK_FLAG_DIRECTORY : 0);
  if (CreateSymbolicLinkW(native(p).c_str(), backslashes(target).c_str(), flags)) return;
  if (GetLastError() == ERROR_PRIVILEGE_NOT_HELD)
    fail("link " + p + ": Windows allows links only in developer mode or as administrator");
  failLast("link " + p);
}
void copyFile(const string& from, const string& to) {
  if (info(to, true).is("file")) readOnly(realPath(to), false);
  if (!CopyFileW(native(from).c_str(), native(to).c_str(), FALSE)) failLast("copy " + from + " to " + to);
  readOnly(to, false);
}

static void setTime(const string& p, int64_t seconds, long nanoseconds, bool follow) {
  // FILE_WRITE_ATTRIBUTES also works for read-only files
  DWORD flags = FILE_FLAG_BACKUP_SEMANTICS | (follow ? 0 : FILE_FLAG_OPEN_REPARSE_POINT);
  Handle f(CreateFileW(native(p).c_str(), FILE_WRITE_ATTRIBUTES, shareAll, nullptr, OPEN_EXISTING, flags, nullptr),
           "touch " + p);
  int64_t ticks = (seconds + epoch) * perSecond + nanoseconds / 100;
  FILETIME t = {DWORD(ticks), DWORD(ticks >> 32)};
  if (!SetFileTime(f.h, nullptr, nullptr, &t)) failLast("touch " + p);
}
void copyAttributes(const string& from, const string& to) {
  Info i = info(from, false);
  setTime(to, i.seconds, i.nanoseconds, false);
}
bool rename(const string& from, const string& to) {
  wstring old = native(from), now = native(to);
  auto move = [&] { return MoveFileExW(old.c_str(), now.c_str(), MOVEFILE_REPLACE_EXISTING); };
  if (move()) return true;
  DWORD e = GetLastError();
  if (e == ERROR_ACCESS_DENIED || e == ERROR_ALREADY_EXISTS) {
    // Unlike on Unix, a read-only file or an empty directory is in the way
    Info there = info(to, false);
    if (there.is("dir")) {
      RemoveDirectoryW(now.c_str());
    } else if (there.kind) {
      readOnly(to, false);
    }
  }
  if (persistent(move)) return true;
  if (GetLastError() != ERROR_NOT_SAME_DEVICE) failLast("move " + from + " to " + to);
  return false;
}
void removeOne(const string& p) {
  readOnly(p, false);
  wstring file = native(p);
  // Also set for links to directories, which RemoveDirectoryW removes as well
  bool dir = GetFileAttributesW(file.c_str()) & FILE_ATTRIBUTE_DIRECTORY;
  if (!persistent([&] { return dir ? RemoveDirectoryW(file.c_str()) : DeleteFileW(file.c_str()); }))
    failLast("remove " + p);
}
void touch(const string& p, int64_t seconds, long nanoseconds) { setTime(p, seconds, nanoseconds, true); }

void makeWritable(const string& p) { readOnly(p, false); }
void makeExecutable(const string&) {}

// --- Programs

bool NameOrder::operator()(const string& a, const string& b) const {
  return CompareStringOrdinal(wide(a).c_str(), -1, wide(b).c_str(), -1, TRUE) == CSTR_LESS_THAN;
}
string programFile(const string& p) {
  for (auto e : programExtensions)
    if (endsWith(p, e) && info(p, true).is("file")) return p;
  for (auto e : programExtensions)
    if (info(p + e, true).is("file")) return p + e;
  return "";
}

// Quotes an argument the way that the C runtime of the program takes the command line apart
// and also the way that cmd.exe splits the arguments of batch files
static string quotedWord(const string& w, bool batch) {
  if (!w.empty() && w.find_first_of(batch ? " \t\n\v\"=,;()" : " \t\n\v\"") == string::npos) return w;
  string out = "\"";
  size_t backslashes = 0;
  for (char c : w) {
    if (c == '\\') {
      backslashes++;
      continue;
    }
    out.append(c == '"' ? backslashes * 2 + 1 : backslashes, '\\');
    backslashes = 0;
    out += c;
  }
  out.append(backslashes * 2, '\\');
  return out + '"';
}

static SECURITY_ATTRIBUTES inherited = {sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};

// A temporary file that is gone when it is closed. Unlike with pipes, nobody has to read while the program
// still writes
static Handle memory(const string& data = "") {
  wchar_t dir[MAX_PATH + 1], name[MAX_PATH + 1];
  if (!GetTempPathW(MAX_PATH + 1, dir) || !GetTempFileNameW(dir, L"host", 0, name)) failLast("temporary file");
  Handle f(CreateFileW(name, GENERIC_READ | GENERIC_WRITE, shareAll, &inherited, CREATE_ALWAYS,
                       FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, nullptr),
           "temporary file");
  writeAll(f.h, data, "temporary file");
  if (SetFilePointer(f.h, 0, nullptr, FILE_BEGIN) == INVALID_SET_FILE_POINTER) failLast("temporary file");
  return f;
}
static string contents(const Handle& f) {
  if (SetFilePointer(f.h, 0, nullptr, FILE_BEGIN) == INVALID_SET_FILE_POINTER) failLast("temporary file");
  return readAll(f.h, "temporary file");
}

// Returns the process, or nullptr and the error
static HANDLE spawn(const vector<string>& words, const Environment& env, const string& cwd, HANDLE in, HANDLE out,
                    HANDLE err, string& error) {
  string program = find(words[0], env, cwd);
  if (program.empty()) {
    error = "not found";
    return nullptr;
  }
  // cmd.exe runs these, and it has no way to quote all characters
  bool batch = endsWith(program, ".bat") || endsWith(program, ".cmd");
  string line;
  for (auto w : words) {
    if (batch && line.empty()) {
      // cmd.exe searches the first word again, and in the current directory first
      w = program;
      std::replace(w.begin(), w.end(), '/', '\\');
    }
    if (batch && w.find_first_of("\"%&|<>^!\r\n") != string::npos) {
      error = "a batch file cannot take the argument " + w;
      return nullptr;
    }
    line += (line.empty() ? "" : " ") + quotedWord(w, batch);
  }
  wstring command = wide(line);
  if (command.size() >= 32767) {
    error = "the command line has " + std::to_string(command.size()) + " characters, Windows allows 32766";
    return nullptr;
  }
  wstring block;
  for (auto& [k, v] : env) block += wide(k + "=" + v) + L'\0';
  block += L'\0';

  STARTUPINFOEXW si = {};
  si.StartupInfo.cb = sizeof si;
  si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
  si.StartupInfo.hStdInput = in;
  si.StartupInfo.hStdOutput = out;
  si.StartupInfo.hStdError = err;
  // Without this list, a program started by another thread at the same time would inherit our pipes too, and
  // their readers would never see the end
  vector<HANDLE> handles;
  for (HANDLE h : {in, out, err})
    if (h && h != INVALID_HANDLE_VALUE && !std::count(handles.begin(), handles.end(), h)) handles.push_back(h);
  SIZE_T size = 0;
  InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
  vector<char> list(size);
  si.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(list.data());
  if (!InitializeProcThreadAttributeList(si.lpAttributeList, 1, 0, &size)) failLast("start " + words[0]);
  if (!UpdateProcThreadAttribute(si.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles.data(),
                                 handles.size() * sizeof(HANDLE), nullptr, nullptr))
    failLast("start " + words[0]);

  PROCESS_INFORMATION process = {};
  wstring dir = backslashes(cwd);
  BOOL ok = CreateProcessW(backslashes(program).c_str(), command.data(), nullptr, nullptr, TRUE,
                           EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT, block.data(), dir.c_str(),
                           &si.StartupInfo, &process);
  if (!ok) error = message(GetLastError());
  DeleteProcThreadAttributeList(si.lpAttributeList);
  if (!ok) return nullptr;
  CloseHandle(process.hThread);
  return process.hProcess;
}
// Waits for its program, also when an error ends execute()
struct Process {
  HANDLE h;  // nullptr when it did not start
  explicit Process(HANDLE h) : h(h) {}
  Process(Process&& other) : h(std::exchange(other.h, nullptr)) {}
  ~Process() { wait(); }
  int wait() {
    if (!h) return 127;
    DWORD code = 127;
    bool ended = WaitForSingleObject(h, INFINITE) == WAIT_OBJECT_0 && GetExitCodeProcess(h, &code);
    CloseHandle(std::exchange(h, nullptr));
    return ended ? int(code) : 127;
  }
};

Result execute(const Call& c, bool keepOut, bool keepErr) {
  // Before the files: these close first, and then the programs come to an end
  vector<Process> processes;
  processes.reserve(c.stages.size());
  vector<string> errors;
  Handle in = c.in.empty() ? Handle(CreateFileW(L"NUL", GENERIC_READ, shareAll, &inherited, OPEN_EXISTING, 0, nullptr),
                                    "read NUL")
                           : memory(c.in);
  Handle out, err;
  if (!c.out.empty()) {
    out = Handle(CreateFileW(native(c.out).c_str(), GENERIC_WRITE, shareAll, &inherited, CREATE_ALWAYS, 0, nullptr),
                 "write " + c.out);
    keepOut = false;
  } else if (keepOut) {
    out = memory();
  }
  if (keepErr) err = memory();

  for (auto& words : c.stages) {
    Handle next, writer;
    bool last = &words == &c.stages.back();
    if (!last && !CreatePipe(&next.h, &writer.h, &inherited, 0)) failLast("pipe");
    string error;
    HANDLE to = !last ? writer.h : out.h ? out.h : GetStdHandle(STD_OUTPUT_HANDLE);
    processes.emplace_back(
        spawn(words, c.env, c.cwd, in.h, to, keepErr ? err.h : GetStdHandle(STD_ERROR_HANDLE), error));
    errors.push_back(error.empty() ? "" : words[0] + ": " + error + "\n");
    in = std::move(next);
  }
  in = Handle();

  vector<int> codes;
  for (auto& p : processes) codes.push_back(p.wait());
  Result r;
  r.code = exitCode(codes);
  if (keepOut) r.out = contents(out);
  if (keepErr) r.err = contents(err);
  for (auto& e : errors) r.err += e;
  return r;
}

// Windows cannot replace a process, so wait for the program and end like it
void replaceBy(const vector<string>& words, const Environment& env, const string& cwd) {
  string error;
  Process p(spawn(words, env, cwd, GetStdHandle(STD_INPUT_HANDLE), GetStdHandle(STD_OUTPUT_HANDLE),
                  GetStdHandle(STD_ERROR_HANDLE), error));
  if (!p.h) fail(words[0] + ": " + error);
  // Ctrl-C reaches the program too, which decides what to do with it
  SetConsoleCtrlHandler(nullptr, TRUE);
  exit(p.wait());
}

vector<string> start(int, char**) {
  for (int fd : {1, 2}) _setmode(fd, _O_BINARY);
  for (DWORD h : {STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE})
    SetHandleInformation(GetStdHandle(h), HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
  int n;
  std::unique_ptr<LPWSTR, HLOCAL(WINAPI*)(HLOCAL)> words(CommandLineToArgvW(GetCommandLineW(), &n), LocalFree);
  if (!words) failLast("command line");
  vector<string> out;
  for (int i = 0; i < n; i++) out.push_back(narrow(words.get()[i]));
  return out;
}
Environment environment() {
  Environment env;
  std::unique_ptr<wchar_t, BOOL(WINAPI*)(LPWCH)> block(GetEnvironmentStringsW(), FreeEnvironmentStringsW);
  for (const wchar_t* e = block.get(); *e; e += wcslen(e) + 1) {
    string entry = narrow(e);
    size_t eq = entry.find('=');
    // "=C:" and the like hold the current directory of each drive
    if (eq == 0 || eq == string::npos) continue;
    string name = entry.substr(0, eq);
    // Names ignore case there, and Windows itself writes "Path"
    if (!_stricmp(name.c_str(), "PATH")) name = "PATH";
    env[name] = entry.substr(eq + 1);
  }
  return env;
}

}  // namespace sys

#endif
