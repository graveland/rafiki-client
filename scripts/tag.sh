#!/bin/sh
# Tags HEAD as v<app version>-<build> and prints the tag. The app version is the first two parts of the
# pinned rafiki release, the build is the number of commits, as BUILD in the Makefile.
set -eu
cd "$(dirname "$0")/.."
version=$(sed -n 's/.*rafiki\.git", exact: "\([0-9]*\.[0-9]*\)\..*/\1/p' RafikiKit/Package.swift)
[ -n "$version" ] || { echo "RafikiKit/Package.swift names no rafiki release" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "commit the changes first" >&2; exit 1; }
tag="v$version-$(git rev-list --count HEAD)"
[ "$(git rev-parse -q --verify "refs/tags/$tag^{commit}")" != "$(git rev-parse HEAD)" ] || { echo "$tag"; exit; }
top=$(sed -n 's/^## //p' CHANGELOG.md | head -1)
[ "$top" = "${tag#v}" ] || { echo "CHANGELOG.md starts with $top and needs a section ${tag#v}" >&2; exit 1; }
git tag "$tag"
echo "$tag"
