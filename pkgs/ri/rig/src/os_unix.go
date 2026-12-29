//go:build unix

package main

import (
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

const pathSeps = "/"

// the umask can only be read by a change, so once at the start and before there are threads
var umask = func() fs.FileMode {
	m := unix.Umask(0o022)
	unix.Umask(m)
	return fs.FileMode(m)
}()

func findProgram(p string) (string, error) {
	fi, err := os.Stat(p)
	if err != nil {
		return "", err
	}
	if fi.IsDir() || fi.Mode()&0o111 == 0 {
		return "", &fs.PathError{Op: "exec", Path: p, Err: fs.ErrPermission}
	}
	return p, nil
}

func canAccess(p string, what byte) bool {
	return unix.Access(p, map[byte]uint32{'r': unix.R_OK, 'w': unix.W_OK, 'x': unix.X_OK}[what]) == nil
}

// exitCode: as in a shell, 128 + the signal. pipe: nobody read what it wrote
func exitCode(e *exec.ExitError) (code int, pipe bool) {
	if ws, ok := e.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
		return 128 + int(ws.Signal()), ws.Signal() == syscall.SIGPIPE
	}
	return e.ExitCode(), false
}

func isPipeClosed(err error) bool  { return errors.Is(err, syscall.EPIPE) }
func isNoFormat(err error) bool    { return errors.Is(err, syscall.ENOEXEC) }
func isOtherDevice(err error) bool { return errors.Is(err, syscall.EXDEV) }

type inode struct{ dev, ino uint64 }

// inodeOf: ok when the file has more names than one
func inodeOf(_ string, fi fs.FileInfo) (inode, bool) {
	s, ok := fi.Sys().(*syscall.Stat_t)
	if !ok {
		return inode{}, false
	}
	return inode{uint64(s.Dev), uint64(s.Ino)}, s.Nlink > 1
}

// copyOwner: only root can give files away, so cp -p goes on without it
func copyOwner(p string, fi fs.FileInfo) {
	if s, ok := fi.Sys().(*syscall.Stat_t); ok {
		_ = os.Lchown(p, int(s.Uid), int(s.Gid))
	}
}

func setLinkTime(p string, t time.Time) error {
	ts := unix.NsecToTimespec(t.UnixNano())
	return unix.UtimesNanoAt(unix.AT_FDCWD, p, []unix.Timespec{ts, ts}, unix.AT_SYMLINK_NOFOLLOW)
}

// rename: os.Rename refuses each directory as its target, also an empty one
func rename(from, to string) error {
	if err := syscall.Rename(from, to); err != nil {
		return &os.LinkError{Op: "rename", Old: from, New: to, Err: err}
	}
	return nil
}

func envName(n string) string { return n }
