// What host.cpp needs from the operating system. system_posix.cpp and system_windows.cpp implement it,
// except for find() and exitCode().
//
// Paths are UTF-8 and separated by "/" on every system. On Windows they start with a drive, as in "C:/a". Errors
// are thrown as std::runtime_error
#pragma once

#include <cstdint>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

using std::string;
using std::vector;

[[noreturn]] inline void fail(const string& what) { throw std::runtime_error(what); }

namespace sys {

// Windows ignores the case of variable names
struct NameOrder {
  bool operator()(const string& a, const string& b) const;
};
using Environment = std::map<string, string, NameOrder>;

// --- Files

struct Info {
  const char* kind = nullptr;  // file, dir, link, other, or nullptr when nothing is there
  int64_t seconds = 0;         // mtime
  long nanoseconds = 0;
  double size = 0;
  bool executable = false;

  bool is(const char* k) const { return kind && string(kind) == k; }
};
Info info(const string& path, bool follow);
vector<string> names(const string& dir);
string linkTarget(const string& path);
// The absolute path without links
string realPath(const string& path);

string slurp(const string& path, size_t limit = SIZE_MAX);
// Also overwrites read-only files
void spill(const string& path, const string& data);
// Returns false if something is there already
bool makeDir(const string& path);
// Windows has separate kinds of links for files and for directories
void makeLink(const string& target, const string& path, bool toDir);
// Copies the contents of a file and whether it is executable. The copy is writable
void copyFile(const string& from, const string& to);
// Copies mtime and, for directories, the mode
void copyAttributes(const string& from, const string& to);
// Returns false if that is another file system
bool rename(const string& from, const string& to);
// Removes a file, a link or an empty directory
void removeOne(const string& path);
void touch(const string& path, int64_t seconds, long nanoseconds);
// Lets the owner read and change a file, or list and change a directory
void makeWritable(const string& path);
// Does nothing on Windows, where the extension decides
void makeExecutable(const string& path);

// --- Programs

// Between the directories in PATH
extern const char listSeparator;
extern const bool isWindows;

struct Call {
  vector<vector<string>> stages;
  string cwd;
  Environment env;
  string in, out;
  bool trace = true;
};
struct Result {
  int code = 0;
  string out, err;
};
bool isAbsolute(const string& path);
// Returns the file that runs as `path`, such as path.exe on Windows, or ""
string programFile(const string& path);
// Returns "" when the program is not on PATH. One with a "/" is taken as it is, like execvp does
string find(const string& program, const Environment& env, const string& cwd);
// The exit code of a pipe, from the ones of its stages: the first that failed
int exitCode(const vector<int>& stages);
// Runs all stages of a pipe at once and optionally captures output and errors
Result execute(const Call& call, bool keepOut, bool keepErr);
// Runs a program in place of this one, with the same terminal
[[noreturn]] void replaceBy(const vector<string>& words, const Environment& env, const string& cwd);

// Sets up this process and returns its arguments
vector<string> start(int argc, char** argv);
Environment environment();

}  // namespace sys
