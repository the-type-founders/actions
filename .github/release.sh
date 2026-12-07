#!/usr/bin/env bash
#
# Tags origin/main with the next vMAJOR.N.0, which never moves, and moves
# vMAJOR to it. Repositories that pin these actions by SHA get Dependabot
# updates from the vMAJOR.N.0 tags; those that use @vMAJOR keep following the
# latest release.
#
# Usage: .github/release.sh MAJOR

set -Eeuo pipefail

major=$1

git fetch --tags --force origin main

last=$(git tag --list "v${major}.*.*" | sed "s/^v${major}\.//; s/\..*//" | sort -n | tail -1)
version="${major}.$((${last:-0} + 1)).0"

echo "Releasing version ${version}..."
git tag --sign --message "Release v${version}" "v${version}" origin/main
git tag --force "v${major}" origin/main
git push origin "v${version}"
git push --force origin "v${major}"
