#!/bin/sh
# notes.sh [<tag>]: prints the changes in CHANGELOG.md since that tag, or those of the newest build.
set -eu
cd "$(dirname "$0")/.."
last=${1:-}
awk -v last="${last#v}" '
	/^## / { if (last == "" ? seen : $2 == last) { found = 1; exit } seen = 1; next }
	seen && NF { print }
	END { if (last != "" && !found) { print "CHANGELOG.md has no section " last > "/dev/stderr"; exit 1 } }
' CHANGELOG.md
