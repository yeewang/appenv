#!/bin/bash
# Exercise the installed, enabled extension through the kernel, including remount.
set -euo pipefail
app="${1:-$HOME/Applications/AppEnv.app}"
snapshot=$(mktemp -d /private/tmp/appenv-delete.XXXXXX)/Test.appenvfs
home="$snapshot/Home"
mkdir -p "$home/nested"
uuidgen | tr -d '\n' > "$snapshot/VolumeID"
echo keep > "$home/control"
echo old > "$home/nested/existing"
volume=
eject() {
    [[ -n "$volume" ]] || return 0
    mount | grep -Fq "$snapshot/ on $volume (appenvfs," || return 1
    swift -e 'import AppKit
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: CommandLine.arguments[1])) }
        catch { print(error); exit(1) }' "$volume" || return 1
    volume=
}
trap 'eject && rm -r "${snapshot%/*}"' EXIT
mount_test() {
    volume=$("$app/Contents/MacOS/appenv-mount" "$snapshot")
    mount | grep -F "$snapshot/ on $volume (appenvfs,"
    [[ $(cat "$volume/control") == keep ]]
}
check_removed() {
    for base in "$volume" "$home"; do
        for path in nested/existing renamed; do
            if [[ -e "$base/$path" ]]; then
                echo "Deletion failed: $base/$path still exists" >&2
                exit 1
            fi
        done
    done
}
mount_test
[[ $(cat "$volume/nested/existing") == old ]]
if rmdir "$volume/nested" 2>/dev/null; then
    echo "Unexpected success removing a nonempty directory" >&2
    exit 1
fi
rm "$volume/nested/existing"
echo new > "$volume/created"
mv "$volume/created" "$volume/renamed"
[[ $(cat "$home/renamed") == new ]]
rm "$volume/renamed"
check_removed
eject
mount_test
check_removed
eject
echo "FSKit deletion and remount passed"
