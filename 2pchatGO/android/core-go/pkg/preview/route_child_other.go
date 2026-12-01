//go:build !windows

package preview

import "io"

func newRouteJob(_ uint32) (io.Closer, error) {
	return nil, ErrRoute
}
