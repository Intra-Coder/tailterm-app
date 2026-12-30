temporary=$1 original=$2 lock=$3 group=$4 mode=$5
size=$6 modified=$7 digest=$8
retries=3
# Some mkdir implementations report success if a competing mkdir won the race.
# Noclobber excludes racing regular files. Reject existing links and special files too.
until [ ! -e "$lock" ] && [ ! -L "$lock" ] &&
    (umask 077; set -C; : > "$lock") 2>/dev/null; do
    if [ "$retries" -eq 0 ]; then
        echo 'Cannot acquire the save lock' >&2
        exit 1
    fi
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
if [ -n "$digest" ]; then
    [ "$1" = "$size" ] || exit 40
    # Compare the same unsigned 32-bit timestamp carried by SFTP v3.
    if [ -n "$modified" ] && [ "$(($2 & 0xffffffff))" -ne "$modified" ]; then
        exit 40
    fi
    if command -v sha256sum >/dev/null 2>&1; then
        hash=$(sha256sum < "$original") || exit 1
    else
        hash=$(shasum -a 256 < "$original") || exit 1
    fi
    [ "${hash%% *}" = "$digest" ] || exit 40
fi
[ "$3" = "$group" ] && [ "$current_mode" -eq "$mode" ] || exit 41
mv -f -- "$temporary" "$original" || exit 1
