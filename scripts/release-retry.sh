#!/bin/sh
# Starts the release job of the newest tag again if GitHub had no machine for it: GitHub gives up on a
# job that waited 15 minutes for one. A timer calls this every few minutes; it changes nothing when the
# release is out, still being built, or failed for another reason. Needs gh with GH_TOKEN.
set -eu
repo=graveland/rafiki-client
tag=$(gh api "repos/$repo/tags" --jq '.[].name' | sort -V | tail -1)
[ -n "$tag" ] || { echo "no release tag found" >&2; exit 1; }
run=$(gh run list -R "$repo" --workflow release.yml --branch "$tag" --limit 1 \
	--json databaseId,status,conclusion --jq '.[] | "\(.databaseId) \(.status) \(.conclusion)"')
# shellcheck disable=SC2086
set -- $run
echo "$tag: ${run:-no run yet}"
case "${2:-} ${3:-}" in
'completed failure')
	page=$(gh run view "$1" -R "$repo")
	case $page in
	*'not acquired by Runner'*) gh run rerun "$1" -R "$repo" && echo "started again" ;;
	*) echo "the build itself failed: gh run view $1 -R $repo --log-failed" ;;
	esac ;;
esac
