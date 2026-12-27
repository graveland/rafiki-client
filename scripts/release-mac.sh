#!/bin/sh
# Builds the Mac app for download into build/mac-release: signed with the Developer ID, notarized,
# zipped, and with the appcast that offers it to installed apps. HEAD must have a release tag.
#
# NOTARY_KEY_PATH, NOTARY_KEY_ID and NOTARY_ISSUER_ID name an App Store Connect API key.
# SPARKLE_KEY is the private half of SUPublicEDKey in Info-macOS.plist, in base64.
# PREVIOUS_TAG is the last published release, where the notes begin; by default the tag before.
set -eu
cd "$(dirname "$0")/.."
: "${NOTARY_KEY_PATH:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER_ID:?}" "${SPARKLE_KEY:?}"
tag=$(git describe --tags --exact-match --match 'v*-*')
out=build/mac-release
rm -rf "$out" && mkdir -p "$out/export" "$out/dist"

# These reach the package targets too, which name no team of their own.
make archive-macos MAC_SIGNING='CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=8B8XRB5F6E CODE_SIGN_IDENTITY="Developer ID Application"'
xcodebuild -exportArchive -archivePath build/Rafiki-macOS.xcarchive \
	-exportOptionsPlist ExportOptions-mac.plist -exportPath "$out/export"
app="$out/export/Rafiki.app"
codesign --verify --deep --strict "$app"

# The notary service takes an archive, but the ticket is stapled to the app itself.
ditto -c -k --sequesterRsrc --keepParent "$app" "$out/notarize.zip"
xcrun notarytool submit "$out/notarize.zip" --wait --timeout 30m \
	--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" \
	--output-format json | tee "$out/notary.json"
grep -q '"status" *: *"Accepted"' "$out/notary.json" || { echo "notarization failed" >&2; exit 1; }
xcrun stapler staple "$app"
spctl --assess --type execute --verbose "$app"

name="Rafiki-${tag#v}"
ditto -c -k --sequesterRsrc --keepParent "$app" "$out/dist/$name.zip"
previous=${PREVIOUS_TAG:-$(git describe --tags --abbrev=0 --match 'v*-*' "$tag^" 2>/dev/null || true)}
git log --no-merges --format='- %s' "${previous:+$previous..}$tag" >"$out/dist/$name.md"
printf '%s' "$SPARKLE_KEY" |
	build/release/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file - \
		--embed-release-notes --link https://github.com/graveland/rafiki-client \
		--download-url-prefix "https://github.com/graveland/rafiki-client/releases/download/$tag/" \
		"$out/dist"
grep -q 'sparkle:edSignature' "$out/dist/appcast.xml" || { echo "the appcast is not signed" >&2; exit 1; }
ls -l "$out/dist"
