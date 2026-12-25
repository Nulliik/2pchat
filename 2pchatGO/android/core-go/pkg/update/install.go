package update

import (
	"archive/zip"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

const (
	// Program is the application in a package for Windows.
	Program = "twopchat_preview.exe"
	// Helper replaces it, from the folder of the new version.
	Helper = "2pchat_update.exe"

	previousDir   = ".previous"
	maxUnpacked   = 1 << 30
	maxEntries    = 5000
	maxEntryName  = 200
	reservedNames = "<>:\"|?*\\"
)

// Unpack writes a package into a new folder. It must hold the application and the
// helper, and nothing outside the folder.
func Unpack(path, dir string) error {
	archive, err := zip.OpenReader(path)
	if err != nil {
		return ErrUpdate
	}
	defer archive.Close()
	if len(archive.File) > maxEntries {
		return ErrUpdate
	}
	// What an earlier try left.
	if os.RemoveAll(dir) != nil || os.MkdirAll(dir, 0o700) != nil {
		return ErrUpdate
	}
	var total int64
	for _, entry := range archive.File {
		name := strings.TrimPrefix(entry.Name, "./")
		if name == "" {
			continue
		}
		folder := strings.HasSuffix(name, "/")
		local := filepath.FromSlash(strings.TrimSuffix(name, "/"))
		if len(name) > maxEntryName || strings.ContainsAny(name, reservedNames) || !filepath.IsLocal(local) ||
			windowsDevice(name) || strings.HasPrefix(local, previousDir) || entry.Mode()&fs.ModeType&^fs.ModeDir != 0 {
			return ErrUpdate
		}
		target := filepath.Join(dir, local)
		if folder {
			if os.MkdirAll(target, 0o700) != nil {
				return ErrUpdate
			}
			continue
		}
		written, err := unpackFile(entry, target, maxUnpacked-total)
		if err != nil {
			return ErrUpdate
		}
		total += written
	}
	for _, needed := range []string{Program, Helper} {
		if info, err := os.Stat(filepath.Join(dir, needed)); err != nil || !info.Mode().IsRegular() {
			return ErrUpdate
		}
	}
	return nil
}

// windowsDevice reports whether a part of the name is one Windows keeps for a device
// (NUL, CON, COM1, ...) or ends in a dot or a space, which Windows drops. A package
// is unpacked on Windows, so it is checked the same way wherever it is checked.
func windowsDevice(name string) bool {
	for _, part := range strings.Split(strings.TrimSuffix(name, "/"), "/") {
		if strings.HasSuffix(part, ".") || strings.HasSuffix(part, " ") {
			return true
		}
		base, _, _ := strings.Cut(part, ".")
		base = strings.ToUpper(strings.TrimRight(base, " "))
		switch base {
		case "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$":
			return true
		}
		if len(base) >= 4 && (strings.HasPrefix(base, "COM") || strings.HasPrefix(base, "LPT")) {
			switch base[3:] {
			case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "¹", "²", "³":
				return true
			}
		}
	}
	return false
}

func unpackFile(entry *zip.File, target string, limit int64) (int64, error) {
	in, err := entry.Open()
	if err != nil {
		return 0, err
	}
	defer in.Close()
	if err := os.MkdirAll(filepath.Dir(target), 0o700); err != nil {
		return 0, err
	}
	out, err := os.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o700)
	if err != nil {
		return 0, err
	}
	n, err := io.Copy(out, io.LimitReader(in, limit+1))
	if closeErr := out.Close(); err == nil {
		err = closeErr
	}
	if err == nil && n > limit {
		err = ErrUpdate
	}
	return n, err
}

// Replace puts the files of one folder in place of those of another, or leaves
// everything as it was. Files that run may be moved, but not overwritten.
func Replace(from, to string) (err error) {
	if _, err := os.Stat(filepath.Join(to, Program)); err != nil {
		return ErrUpdate // not a folder of the application
	}
	var files []string
	err = filepath.WalkDir(from, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		if !d.Type().IsRegular() {
			return ErrUpdate
		}
		local, err := filepath.Rel(from, path)
		files = append(files, local)
		return err
	})
	if err != nil {
		return ErrUpdate
	}
	// A version before that still ran may have kept it.
	previous, err := os.MkdirTemp(to, previousDir+"-")
	if err != nil {
		return ErrUpdate
	}
	var moved, made []string
	defer func() {
		if err == nil {
			Clean(to)
			return
		}
		for _, f := range made {
			_ = os.Remove(filepath.Join(to, f))
		}
		for _, f := range moved {
			_ = os.Rename(filepath.Join(previous, f), filepath.Join(to, f))
		}
		Clean(to)
	}()
	for _, f := range files {
		target := filepath.Join(to, f)
		if _, statErr := os.Lstat(target); statErr == nil {
			kept := filepath.Join(previous, f)
			if os.MkdirAll(filepath.Dir(kept), 0o700) != nil || os.Rename(target, kept) != nil {
				return ErrUpdate
			}
			moved = append(moved, f)
		}
		made = append(made, f)
		if copyFile(filepath.Join(from, f), target) != nil {
			return ErrUpdate
		}
	}
	return nil
}

// Clean removes what earlier versions left, as far as nothing uses it.
func Clean(to string) {
	left, _ := filepath.Glob(filepath.Join(to, previousDir+"-*"))
	for _, dir := range left {
		_ = os.RemoveAll(dir)
	}
}

func copyFile(from, to string) error {
	in, err := os.Open(from)
	if err != nil {
		return err
	}
	defer in.Close()
	if err := os.MkdirAll(filepath.Dir(to), 0o755); err != nil {
		return err
	}
	out, err := os.OpenFile(to, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o755)
	if err != nil {
		return err
	}
	_, err = io.Copy(out, in)
	if err == nil {
		err = out.Sync()
	}
	if closeErr := out.Close(); err == nil {
		err = closeErr
	}
	return err
}
