#!/bin/sh
# Tags HEAD as v<rafiki version>-<n>, the next free n for the pinned rafiki release, and prints the
# tag. A commit that has one keeps it.
set -eu
cd "$(dirname "$0")/.."
version=$(sed -n 's/.*rafiki\.git", exact: "\([0-9.]*\)".*/\1/p' RafikiKit/Package.swift)
[ -n "$version" ] || { echo "RafikiKit/Package.swift names no rafiki release" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "commit the changes first" >&2; exit 1; }
git describe --tags --exact-match --match "v$version-*" 2>/dev/null && exit
last=$(git tag --list "v$version-*" | sed 's/.*-//' | sort -n | tail -1)
tag="v$version-$((${last:-0} + 1))"
top=$(sed -n 's/^## //p' CHANGELOG.md | head -1)
[ "$top" = "${tag#v}" ] || { echo "CHANGELOG.md starts with $top and needs a section ${tag#v}" >&2; exit 1; }
git tag "$tag"
echo "$tag"
