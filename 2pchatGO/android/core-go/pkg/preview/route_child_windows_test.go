package preview

import (
	"os"
	"os/exec"
	"testing"
	"time"
)

func TestWindowsRouteJobClosesChild(t *testing.T) {
	if job, err := newRouteJob(uint32(os.Getpid())); err == nil {
		t.Fatalf("the owner was accepted as a child: %v", job)
	}
	binary, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	child := exec.Command(binary, "-test.run=^TestRouteJobChildFixture$")
	child.Env = append(os.Environ(), "TWOPCHAT_ROUTE_JOB_FIXTURE=1")
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	defer child.Process.Kill()
	wait := make(chan error, 1)
	go func() { wait <- child.Wait() }()
	job, err := newRouteJob(uint32(child.Process.Pid))
	if err != nil {
		t.Fatal(err)
	}
	if err := job.Close(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-wait:
	case <-time.After(5 * time.Second):
		t.Fatal("child remained after the job closed")
	}
}

func TestRouteJobChildFixture(t *testing.T) {
	if os.Getenv("TWOPCHAT_ROUTE_JOB_FIXTURE") == "1" {
		time.Sleep(30 * time.Second)
	}
}
