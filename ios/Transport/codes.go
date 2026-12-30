// Package transport is Tailterm's SSH and SFTP transport for iPhone and iPad,
// bound to Swift with gomobile. It moves bytes and reports what happened.
//
// The caller resolves and filters addresses, decides whether a host key is
// trusted, reads what a banner means and owns every decision about a save. The
// transport keeps no identity after a connection ends and offers no credential.
//
// Every call that waits is unblocked by Connection.Close. There are no
// callbacks: the caller pulls events and output, so nothing arrives after Close.
//
// Paths and commands are bytes, because file names on a Machine need not be
// UTF-8. Byte slices from the caller are copied when they outlive the call.
package transport

// Every error's text is exactly one of these codes. Text from the Machine never
// crosses the interface.
const (
	// How a connection ends. Connection.End and the final Event report it.
	CodeClosed            = "closed"            // the caller closed it
	CodeUnreachable       = "unreachable"       // no TCP connection, or no host key within the limit
	CodeHostKeyRefused    = "hostKeyRefused"    // the caller did not trust the key
	CodeHostKeyUnanswered = "hostKeyUnanswered" // the caller did not answer in time
	CodeHostKeyChanged    = "hostKeyChanged"    // another key in a re-exchange, even one the caller trusts
	CodeLoginRefused      = "loginRefused"      // the Machine refused the none method
	CodeLoginTimeout      = "loginTimeout"      // the login stayed held past the limit
	CodeDropped           = "dropped"           // the network or the Machine ended it
	CodeFlooded           = "flooded"           // more unread banners than any Machine sends
	CodeInternal          = "internal"          // a defect here; the connection is closed

	// Misuse by the caller. Nothing was sent.
	CodeInvalidArgument = "invalidArgument"
	CodeWrongState      = "wrongState" // out of order, or not what this connection was opened for

	// Channels and commands.
	CodeChannelRefused = "channelRefused" // no session channel, terminal or shell
	CodeCommandRefused = "commandRefused" // the Machine answered that it did not run the command

	// The channel to the Machine's own loopback.
	CodeForwardingDenied      = "forwardingDenied"
	CodeForwardingUnsupported = "forwardingUnsupported"
	CodePortRefused           = "portRefused"
	CodeTargetConnectFailed   = "targetConnectFailed"

	// Files.
	CodeFilesUnavailable = "filesUnavailable" // no SFTP subsystem
	CodeMissing          = "missing"
	CodePermission       = "permission"
	CodeNotFile          = "notFile" // not a regular file
	CodeTooManyLinks     = "tooManyLinks"
	CodeFileFailed       = "fileFailed" // refused for another reason, or an answer that breaks the protocol
)

// How a channel ended, in Output.End. CodeChannelRefused and CodeCommandRefused
// mean that a command did not run. After EndEOF or a connection code it may have
// run, even partly.
const (
	EndExited = "exited" // Output.Status holds the exit status
	EndSignal = "signal" // killed by a signal
	EndEOF    = "eof"    // the Machine closed the channel without a status
)

type failure string

func (f failure) Error() string { return string(f) }
