package preview

import (
	"io"
	"unsafe"

	"golang.org/x/sys/windows"
)

type routeJob windows.Handle

func (job routeJob) Close() error {
	return windows.CloseHandle(windows.Handle(job))
}

func newRouteJob(pid uint32) (io.Closer, error) {
	child, err := windows.OpenProcess(windows.PROCESS_SET_QUOTA|windows.PROCESS_TERMINATE, false, pid)
	if err != nil {
		return nil, err
	}
	defer windows.CloseHandle(child)
	if err := checkChildProcess(pid); err != nil {
		return nil, err
	}
	job, err := windows.CreateJobObject(nil, nil)
	if err != nil {
		return nil, err
	}
	var limits windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION
	limits.BasicLimitInformation.LimitFlags = windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
	if _, err := windows.SetInformationJobObject(job, windows.JobObjectExtendedLimitInformation,
		uintptr(unsafe.Pointer(&limits)), uint32(unsafe.Sizeof(limits))); err != nil {
		_ = windows.CloseHandle(job)
		return nil, err
	}
	if err := windows.AssignProcessToJobObject(job, child); err != nil {
		_ = windows.CloseHandle(job)
		return nil, err
	}
	return routeJob(job), nil
}

func checkChildProcess(pid uint32) error {
	owner := windows.GetCurrentProcessId()
	if pid == owner {
		return ErrRoute
	}
	snapshot, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(snapshot)
	var entry windows.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	for err := windows.Process32First(snapshot, &entry); err == nil; err = windows.Process32Next(snapshot, &entry) {
		if entry.ProcessID == pid && entry.ParentProcessID == owner {
			return nil
		}
	}
	return ErrRoute
}
