module tailterm.local/transport

go 1.27.4

require (
	github.com/pkg/sftp v1.13.13
	golang.org/x/crypto v0.62.0
)

require (
	github.com/kr/fs v0.1.0 // indirect
	golang.org/x/mobile v0.0.0-20261210021432-8278c22f72ca // indirect
	golang.org/x/mod v0.44.0 // indirect
	golang.org/x/sync v0.25.0 // indirect
	golang.org/x/sys v0.51.0 // indirect
	golang.org/x/tools v0.54.0 // indirect
)

replace github.com/pkg/sftp => ./build/sftp

replace golang.org/x/crypto => ./build/crypto

tool (
	golang.org/x/mobile/cmd/gobind
	golang.org/x/mobile/cmd/gomobile
)
