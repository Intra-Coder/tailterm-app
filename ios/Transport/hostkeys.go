package transport

import (
	"slices"
	"strings"

	"golang.org/x/crypto/ssh"
)

// hostKeyAlgorithms lists the algorithms to offer, with those that produce one
// of the given key types first, in the order given. Certificates are left out:
// the caller compares plain key blobs. SHA-1 signatures are never offered.
func hostKeyAlgorithms(preferred []string) []string {
	var plain []string
	for _, algorithm := range ssh.SupportedAlgorithms().HostKeys {
		if keyType(algorithm) != "" {
			plain = append(plain, algorithm)
		}
	}
	var first []string
	for _, wanted := range preferred {
		for _, algorithm := range plain {
			if keyType(algorithm) == wanted && !slices.Contains(first, algorithm) {
				first = append(first, algorithm)
			}
		}
	}
	for _, algorithm := range plain {
		if !slices.Contains(first, algorithm) {
			first = append(first, algorithm)
		}
	}
	return first
}

// keyType is the type inside the key blob for a signature algorithm, or empty
// for a certificate.
func keyType(algorithm string) string {
	switch {
	case strings.Contains(algorithm, "-cert"):
		return ""
	case algorithm == ssh.KeyAlgoRSASHA256 || algorithm == ssh.KeyAlgoRSASHA512:
		return ssh.KeyAlgoRSA
	}
	return algorithm
}
