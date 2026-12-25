// Command 2pchat-update puts a new version in place of one that has just ended, and
// starts it. It runs from the folder of the new version.
package main

import (
	"flag"
	"os"
	"os/exec"
	"path/filepath"
	"time"

	"twopchat/core/pkg/update"
)

const wait = time.Minute

func main() {
	pid := flag.Int("pid", 0, "the process to wait for")
	to := flag.String("to", "", "the folder of the application")
	flag.Parse()
	self, err := os.Executable()
	if err != nil || *pid < 1 || !filepath.IsAbs(*to) {
		os.Exit(2)
	}
	if process, err := os.FindProcess(*pid); err == nil {
		ended := make(chan struct{})
		go func() {
			_, _ = process.Wait()
			close(ended)
		}()
		select {
		case <-ended:
		case <-time.After(wait):
			os.Exit(1)
		}
	}
	failed := update.Replace(filepath.Dir(self), *to) != nil
	// Either way the user gets the application back.
	app := exec.Command(filepath.Join(*to, update.Program), flag.Args()...)
	app.Dir = *to
	if app.Start() != nil || failed {
		os.Exit(1)
	}
}
