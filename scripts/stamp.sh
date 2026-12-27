#!/bin/sh
# Writes into the built Info.plist the app commit, the rafiki commit of the SDK and, as the app's
# version, the rafiki release of the SDK. Apple allows only numbers and dots in that version, so
# the app's own release, such as 0.9.20-2, is a key of its own. A dirty tree is marked.
set -eu
stamp() {
	commit=$(git -C "$1" rev-parse --short=8 HEAD 2>/dev/null) || { echo unknown; return; }
	[ -z "$(git -C "$1" status --porcelain -- $2 2>/dev/null)" ] || commit="$commit-dirty"
	echo "$commit"
}
plist="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
set_key() {
	/usr/libexec/PlistBuddy -c "Delete :$1" "$plist" >/dev/null 2>&1 || true
	/usr/libexec/PlistBuddy -c "Add :$1 string $2" "$plist"
}
if [ -n "${RAFIKI_SDK_PATH:-}" ]; then
	rafiki=$(stamp "$RAFIKI_SDK_PATH" "sdk/swift Package.swift")
	version=$(git -C "$RAFIKI_SDK_PATH" describe --tags --abbrev=0 --match 'v*')
else
	resolved="$PROJECT_FILE_PATH/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
	pin() { plutil -extract pins json -o - "$resolved" | /usr/bin/python3 -c '
import json, sys
print(next(p["state"][sys.argv[1]] for p in json.load(sys.stdin) if p["identity"] == "rafiki"))' "$1"; }
	rafiki=$(pin revision | cut -c1-8)
	version=$(pin version)
fi
release=$(git -C "$SRCROOT" describe --tags --exact-match --match "v${version#v}-*" 2>/dev/null) || release=$version
set_key RafikiClientRelease "${release#v}"
set_key RafikiClientCommit "$(stamp "$SRCROOT" .)"
set_key RafikiCommit "$rafiki"
set_key CFBundleShortVersionString "${version#v}"
