#!/bin/sh
# Copies the licenses of the libraries linked into the app to App/Licenses, which About lists by
# file name. With --check it changes nothing and fails when a copy is out of date or the app links
# a library that has none. Both read what `make build-macos` left in build/xcode.
#
# "Protocol Buffers.txt" is kept by hand: SwiftProtobuf's generated files carry Google's copyright,
# and its repository has no copy of that license.
set -eu
cd "$(dirname "$0")/.."
checkouts=build/xcode/SourcePackages/checkouts
[ -d "$checkouts" ] || { echo "no checkouts: run make build-macos first" >&2; exit 1; }
check=${1:-}
failed=0

license() {
	if [ "$check" != --check ]; then
		install -m 644 "$checkouts/$2" "App/Licenses/$1.txt"
	elif ! cmp -s "$checkouts/$2" "App/Licenses/$1.txt"; then
		echo "App/Licenses/$1.txt is out of date: run make licenses" >&2
		failed=1
	fi
}
license "Connect" connect-swift/LICENSE
license "SwiftProtobuf" swift-protobuf/LICENSE.txt
license "MarkdownUI" swift-markdown-ui/LICENSE
license "NetworkImage" NetworkImage/LICENSE
license "cmark-gfm" swift-cmark/COPYING
license "Sparkle" Sparkle/LICENSE

[ "$check" = --check ] || exit 0

objects=$(find build/xcode/Build/Intermediates.noindex/Rafiki.build/Debug \
	-name Rafiki.LinkFileList -exec cat {} + | grep -v '/Rafiki\.build/Objects' | sed 's|.*/||' | sort -u)
[ -n "$objects" ] || { echo "no link list: run make build-macos first" >&2; exit 1; }
for object in $objects; do
	case $object in
	RafikiKit.o | RafikiPush.o | RafikiSDK.o) ;;
	Connect.o | SwiftProtobuf.o | MarkdownUI.o | NetworkImage.o | cmark-gfm.o | cmark-gfm-extensions.o) ;;
	*)
		echo "the app links $object, which has no license in scripts/licenses.sh" >&2
		failed=1
		;;
	esac
done
exit $failed
