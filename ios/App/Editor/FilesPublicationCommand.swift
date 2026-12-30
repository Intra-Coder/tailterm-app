import Drafts
import Foundation

/// Apply the same-directory replacement under the Machine's exclusive lock.
/// The complete byte paths remain shell arguments, including non-UTF-8 names.
enum FilesPublicationCommand {
    static func lockPath(for destination: Data) -> Data {
        let folder = destination.prefix(through: destination.lastIndex(of: 47)!)
        return Data(folder) + Data(".tailterm-save-lock".utf8)
    }

    static func make(temporary: Data, destination: Data, group: Int64, mode: Int32, base: Version) -> [UInt8] {
        let lock = lockPath(for: destination)
        let hash = base.sha256.map { String(format: "%02x", $0) }.joined()
        let arguments = [temporary, destination, lock, Data(String(group).utf8), Data(String(mode).utf8),
                         Data(String(base.size).utf8), Data((base.seconds.map { String($0) } ?? "").utf8), Data(hash.utf8)]
        var command = Array("set --".utf8)
        for argument in arguments {
            command += [32, 39]
            for byte in argument {
                if byte == 39 { command += [39, 92, 39, 39] }
                else { command.append(byte) }
            }
            command.append(39)
        }
        command.append(10)
        command += script.utf8
        return command
    }

    private static let script = #"""
    temporary=$1 original=$2 lock=$3 group=$4 mode=$5
    size=$6 modified=$7 digest=$8
    retries=3
    until [ ! -e "$lock" ] && [ ! -L "$lock" ] &&
        (umask 077; set -C; : > "$lock") 2>/dev/null; do
        [ "$retries" -gt 0 ] || exit 43
        retries=$((retries - 1))
        sleep 1
    done
    trap 'rm -- "$lock"' EXIT
    trap 'exit 1' HUP INT TERM

    [ ! -L "$original" ] || exit 41
    [ -e "$original" ] || exit 42
    [ -f "$original" ] && [ -w "$original" ] || exit 41
    if metadata=$(stat -c '%s %Y %g %f' -- "$original" 2>/dev/null); then
        set -- $metadata
        current_mode=$((0x$4 & 07777))
    else
        metadata=$(stat -f '%z %m %g %p' -- "$original") || exit 1
        set -- $metadata
        current_mode=$((0$4 & 07777))
    fi
    [ "$1" = "$size" ] || exit 40
    if [ -n "$modified" ] && [ "$(($2 & 0xffffffff))" -ne "$modified" ]; then
        exit 40
    fi
    if command -v sha256sum >/dev/null 2>&1; then
        hash=$(sha256sum < "$original") || exit 1
    else
        hash=$(shasum -a 256 < "$original") || exit 1
    fi
    [ "${hash%% *}" = "$digest" ] || exit 40
    [ "$3" = "$group" ] && [ "$current_mode" -eq "$mode" ] || exit 41
    mv -f -- "$temporary" "$original" || exit 1
    """#
}
