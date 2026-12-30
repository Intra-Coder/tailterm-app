# A save replaces the file with `mv -f` on the same connection

Status: accepted

The file browser saves an edited `.md` or `.txt` file so that the file on the Machine is never half-written. It writes the text to a unique hidden temporary file in the same folder over SFTP, preserves the original's group and permissions, and then checks for conflicts and replaces the original with `mv -f` under a lock on the Machine, on an exec channel of the same SSH connection. Both names are in the same folder, so `mv` does a single `rename(2)`, which is atomic on the Machine.

The final step is not an SFTP rename for two reasons:

- **A plain SFTP rename may not replace an existing file.** SFTP v3's `SSH_FXP_RENAME` carries no overwrite flag. pkg/sftp, the server that Tailscale SSH runs inside `tailscaled` (`ssh/tailssh/sftp.go`), refuses it over an existing file from v1.13.13 on (commit https://github.com/pkg/sftp/commit/0dcc3be3e14f371087e343803cb196d45a5abaa3, 2026-10-27; https://github.com/pkg/sftp/blob/v1.13.13/server.go#L560-L571). Only the `posix-rename@openssh.com` extension replaces it (https://github.com/pkg/sftp/blob/v1.13.13/packet.go#L1446-L1449).
- **sshlib cannot send that extension.** `org.connectbot.sshlib:sshlib` 0.6.11, the latest release, sends no SFTP extended request except `copy-data`; its generic request method is private and its client class internal (`SftpClientImpl.kt` at tag `v0.6.11`).

Tailscale versions differ here:

| Tailscale | pkg/sftp | Plain SFTP rename over an existing file |
|---|---|---|
| stable v1.106.4 (https://github.com/tailscale/tailscale/blob/v1.106.4/go.mod#L101) | v1.13.11 | silently replaces it |
| `main` from commit `8b6f50cccd` (2026-11-30, "go.mod: bump 6 modules") | v1.13.13 | refused |

The `mv -f` step behaves the same on both. The fake SSH server used by the tests refuses the plain rename, so no test can pass by relying on it.

## The save, step by step

1. The text is encoded as UTF-8 with the file's line endings. More than 1 MiB is refused before accessing the Machine, so the editor can reopen anything it saves.
2. Symbolic links are followed, component by component (up to 40 links). The original is opened for writing without truncation and closed; a writable folder alone does not allow edits to a file the Login user cannot write.
3. Each save exclusively creates a hidden `.tailterm-save-<UUID>` file with mode 0600 in the same folder. If its group differs from the original's, the save sets and verifies the group on the open handle before writing any text. If the Machine does not report the original group or cannot preserve it, the save stops.
4. The text is written in 32 KiB chunks. The temporary file gets the original's permission bits, its modification time is read on its open handle, and it is closed.
5. One exec on the same SSH connection claims the lock in the destination folder. The exec exclusively creates an empty `.tailterm-save-lock` regular file using shell noclobber (`set -C`) and `umask 077`. The mode is normally `0600`; the destination directory’s default ACL may determine the effective permissions. The exec checks for an existing entry, including a dangling symlink or special file, before attempting the redirection. Exclusive file creation decides which competing save acquires the lock. The pathname is unchanged: a lock directory from an older client blocks the file claim, and the lock file blocks an older client's `mkdir`.

   Taking the lock before checking the version serializes competing saves across SSH connections, including saves through a symlink. Using the folder also protects alternate spellings on case-insensitive filesystems. If the lock cannot be acquired within a few seconds, the save fails without touching the original. The exec uses an exit trap to remove the lock it claimed, including after handling `HUP`, `INT`, or `TERM`. An uncatchable termination can leave a lock behind; subsequent saves fail rather than remove it. The Login user can remove an abandoned lock file or older lock directory on the Machine after checking that no save is running.
6. With the lock held, the command checks that the destination is still a writable regular file and its group and permission bits have not changed. Ordinary saves compare size, whole-second modification time and SHA-256 against the editor's version before `mv -f -- '<temporary>' '<original>'`. Confirmed overwrite skips only the version check. The editor receives the version of the file it staged, even if a later save replaces it immediately.
7. A conflict or permission error returns a distinct status. If the exec request is refused, an SFTP round trip distinguishes a refusal from a drop or changed host key.

If staging or replacing fails, the save removes only the temporary file it created, when the connection still allows it. A dropped connection can leave that file behind. Later saves leave it alone because they cannot tell whether another device is still using it. If the connection drops during step 6, the outcome is unknown, but the original is whole either way: unchanged or fully replaced.

## Considered Options

- **Directory lock with `mkdir`.** Rejected after a failing save trace on uutils coreutils 0.10.0 showed one `mkdir(2)` return `EEXIST` while both `mkdir` processes exited successfully and both saves replaced the destination. The [uutils source](https://github.com/uutils/coreutils/blob/0.10.0/src/uu/mkdir/src/mkdir.rs) treats a failed creation as success if the path is now a directory, even without `-p`. [POSIX shell output redirection](https://pubs.opengroup.org/onlinepubs/9799919799/utilities/V3_chap02.html), §2.7.2, specifies atomic creation with noclobber for the regular lock files used by competing saves.
- **Plain SFTP rename.** Rejected: refused over an existing file by Tailscale `main` and the next stable release; on 1.106.x it works only because of the older pkg/sftp.
- **Remove the original, then SFTP rename.** Rejected: between the two requests the file does not exist, and a drop there loses it.
- **Write the original in place (open with truncate).** Rejected: a drop mid-write leaves a half-written file.
- **Write through an exec (`cat > file`).** Rejected: not atomic, for the same reason.
- **Hand-written `posix-rename@openssh.com`.** Open a raw session channel, request the `sftp` subsystem, and write `INIT`, `VERSION` and one `SSH_FXP_EXTENDED` request by hand. Rejected: it is a second SFTP implementation to maintain next to sshlib's.
- **Patch or fork sshlib to expose extended requests.** Deferred: a fork is ours to maintain. If a later sshlib release can send `posix-rename@openssh.com`, the replace step can move back to SFTP and this exec is no longer needed.

## Consequences

- **POSIX shell assumed.** Tailscale SSH runs an exec request as `<Login user's login shell> -c <command>` (https://github.com/tailscale/tailscale/blob/main/ssh/tailssh/incubator.go, `shellArgs`). The paths are quoted for a POSIX shell: each path is in single quotes, and each `'` becomes `'\''`. That is literal in sh, dash, bash and zsh (macOS's default), for every character a file name can hold: spaces, quotes, a leading dash, newlines, backslashes, `$` and backticks. `--` ends `mv`'s options, and the paths are absolute anyway. A Login user whose login shell is not POSIX, such as fish (where `\\` and `\'` are escapes inside single quotes), may get a wrong name or a failed save; this was not tested. `sh`, `rm`, `sleep`, `stat`, `mv` and either `sha256sum` or `shasum` must be available on that shell's `PATH`. The check supports GNU and BSD `stat`.
- **What the replacement keeps.** It keeps the content as edited, the group, and the permission bits. It does not keep the original's owner (the replacement belongs to the Login user), extra hard links, ACLs or extended attributes. setuid and setgid bits may be dropped by the Machine's `chmod`.
- **Folder write permission is needed.** A save into a folder the Login user cannot write fails at step 3 with PermissionDenied, and the original is untouched.
- **Version check.** The lock coordinates Tailterm saves; it does not protect against other processes changing the lock path. Other processes can also change the destination without taking the lock. Changes they make before the check trigger a conflict if the version differs, including a same-size change within the same second; a change between the check and rename can still race.
- **Session recording.** When the tailnet policy records SSH sessions, the exec carrying `mv` is recorded like any other command.

### Accepted limits

- **No portable no-target-directory flag for `mv`.** GNU `mv -T` treats the target as a file, but macOS's `mv` has no such flag, and POSIX `mv` moves the source into a target that is an existing folder (https://pubs.opengroup.org/onlinepubs/9799919799/utilities/mv.html). If a folder is swapped in at the original's name during a save, between the version check and the rename, the temporary file lands inside that folder under its temporary name instead of replacing anything. Nothing is overwritten or lost; it takes a concurrent change on the Machine.
