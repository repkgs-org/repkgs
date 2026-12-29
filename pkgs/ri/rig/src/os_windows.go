package main

import (
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"time"
)

const pathSeps = `/\`

const umask fs.FileMode = 0

// a program is found without its .exe
func findProgram(p string) (string, error) {
	var err error
	for _, ext := range []string{"", ".exe", ".bat", ".cmd"} {
		var fi os.FileInfo
		if fi, err = os.Stat(p + ext); err == nil && !fi.IsDir() && (ext != "" || strings.Contains(p[strings.LastIndexAny(p, pathSeps)+1:], ".")) {
			return p + ext, nil
		}
	}
	return "", &fs.PathError{Op: "exec", Path: p, Err: fs.ErrNotExist}
}

func canAccess(p string, what byte) bool {
	fi, err := os.Stat(p)
	if err != nil {
		return false
	}
	if what == 'x' && !fi.IsDir() {
		_, err = findProgram(p)
		return err == nil
	}
	return what != 'w' || fi.Mode()&0o200 != 0
}

func exitCode(e *exec.ExitError) (code int, pipe bool) { return e.ExitCode(), false }

func isPipeClosed(err error) bool {
	return errors.Is(err, syscall.ERROR_BROKEN_PIPE) || errors.Is(err, syscall.Errno(232)) // ERROR_NO_DATA
}
func isNoFormat(err error) bool    { return errors.Is(err, syscall.Errno(193)) } // ERROR_BAD_EXE_FORMAT
func isOtherDevice(err error) bool { return errors.Is(err, syscall.Errno(17)) }  // ERROR_NOT_SAME_DEVICE

type inode struct{ dev, ino uint64 }

func inodeOf(fs.FileInfo) (inode, bool)   { return inode{}, false }
func copyOwner(string, fs.FileInfo)       {}
func setLinkTime(string, time.Time) error { return nil }
func rename(from, to string) error        { return os.Rename(from, to) }
func envName(n string) string             { return strings.ToUpper(n) }
