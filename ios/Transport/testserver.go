//go:build tailtermtest

package transport

import "net/netip"

// NewTestConnection reaches the test server on this computer's loopback instead of
// a Machine. It exists only with the build tag tailtermtest, which no release uses.
// Address and port have no other way around the rules of NewConnection.
func NewTestConnection(port, forwardPort int32) (*Connection, error) {
	if port < 1024 || port > 65535 || forwardPort < 0 || forwardPort > 65535 {
		return nil, failure(CodeInvalidArgument)
	}
	server := netip.AddrPortFrom(netip.AddrFrom4([4]byte{127, 0, 0, 1}), uint16(port))
	return newConnection(server, uint16(forwardPort), productLimits), nil
}
