package preview

// SuperviseTor binds a child process to the lifetime of the Windows app and
// this node. A stale node never retains a Windows job handle.
func (n *Node) SuperviseTor(pid uint32) error {
	if n.Route != Onion || pid == 0 {
		return ErrRoute
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.closed || n.routeChild != nil {
		return ErrRoute
	}
	job, err := newRouteJob(pid)
	if err != nil {
		return ErrRoute
	}
	n.routeChild = job
	return nil
}
