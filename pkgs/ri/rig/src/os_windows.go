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

// exitCode: Windows has no signals, but the programs of MSYS and Cygwin have them among themselves. Rig
// sees such an end as the exit code 256 * signal, and gives 128 + the signal, as in a shell
func exitCode(e *exec.ExitError) (code int, pipe bool) {
	const sigpipe = 13
	code = e.ExitCode()
	if sig := code >> 8; code&0xff == 0 && sig > 0 && sig < 65 {
		return 128 + sig, sig == sigpipe
	}
	return code, false
}

func isPipeClosed(err error) bool {
	return errors.Is(err, syscall.ERROR_BROKEN_PIPE) || errors.Is(err, syscall.Errno(232)) // ERROR_NO_DATA
}
func isNoFormat(err error) bool    { return errors.Is(err, syscall.Errno(193)) } // ERROR_BAD_EXE_FORMAT
func isOtherDevice(err error) bool { return errors.Is(err, syscall.Errno(17)) }  // ERROR_NOT_SAME_DEVICE

type inode struct{ dev, ino uint64 }

// inodeOf: ok when the file at p has more names than one. fi comes from Stat or Lstat of p
func inodeOf(p string, fi fs.FileInfo) (inode, bool) {
	name, err := syscall.UTF16PtrFromString(p)
	if err != nil {
		return inode{}, false
	}
	flags := uint32(syscall.FILE_FLAG_BACKUP_SEMANTICS) // also for a directory
	if fi.Mode()&fs.ModeSymlink != 0 {
		flags |= syscall.FILE_FLAG_OPEN_REPARSE_POINT
	}
	h, err := syscall.CreateFile(name, 0, syscall.FILE_SHARE_READ|syscall.FILE_SHARE_WRITE|syscall.FILE_SHARE_DELETE, nil, syscall.OPEN_EXISTING, flags, 0)
	if err != nil {
		return inode{}, false
	}
	defer syscall.CloseHandle(h)
	var i syscall.ByHandleFileInformation
	if err := syscall.GetFileInformationByHandle(h, &i); err != nil {
		return inode{}, false
	}
	return inode{uint64(i.VolumeSerialNumber), uint64(i.FileIndexHigh)<<32 | uint64(i.FileIndexLow)}, i.NumberOfLinks > 1
}

func copyOwner(string, fs.FileInfo)       {}
func setLinkTime(string, time.Time) error { return nil }
func rename(from, to string) error        { return os.Rename(from, to) }
func envName(n string) string             { return strings.ToUpper(n) }
