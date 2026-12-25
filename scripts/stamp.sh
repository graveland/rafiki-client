#!/bin/sh
# Writes the app and rafiki commits into the built Info.plist. A dirty tree is
# marked, because the app builds against whatever ../rafiki has checked out.
set -eu
stamp() {
	commit=$(git -C "$1" rev-parse --short=8 HEAD 2>/dev/null) || { echo unknown; return; }
	[ -z "$(git -C "$1" status --porcelain -- "$2" 2>/dev/null)" ] || commit="$commit-dirty"
	echo "$commit"
}
plist="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
set_key() {
	/usr/libexec/PlistBuddy -c "Delete :$1" "$plist" >/dev/null 2>&1 || true
	/usr/libexec/PlistBuddy -c "Add :$1 string $2" "$plist"
}
set_key RafikiClientCommit "$(stamp "$SRCROOT" .)"
set_key RafikiCommit "$(stamp "$SRCROOT/../rafiki" sdk/swift)"
