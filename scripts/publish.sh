#!/bin/bash
# Publishes the disk image scripts/release.sh built, as a draft first, public only once GitHub's digest of
# each file equals the local one.   scripts/publish.sh <version> <notes.md>
# Push main and the tag v<version> before. After a failure, deal with what it names and run it again.
set -u
fail() { echo "publish: $*" >&2; exit 1; }
cd "$(dirname "$0")/.." || exit 1
ver=${1:-} notes=${2:-} repo=operonlab/runon
[ -n "$ver" ] && [ -f "$notes" ] || fail "usage: scripts/publish.sh <version> <notes.md>"
[ -n "${RELEASE_CHECK_DENY:-}" ] || fail "RELEASE_CHECK_DENY is not set; the notes were not checked"
source scripts/release-lib.sh || fail "cannot read release-lib.sh"
why=$(changelog_ready CHANGELOG.md "$ver") || fail "$why"
grep -qE -e "$RELEASE_CHECK_DENY" "$notes"
[ $? -eq 1 ] || fail "private strings in $notes, or the pattern is not valid"
dmg=dist/Runon-$ver.dmg
[ -f "$dmg" ] && [ -f "$dmg.sha256" ] || fail "no $dmg; run scripts/release.sh $ver"
head=$(git rev-parse HEAD)
[ "$(cat dist/built-from 2>/dev/null)" = "$head" ] || fail "dist/ was not built from HEAD"
tagged=$(gh api "repos/$repo/commits/refs/tags/v$ver" --jq .sha) || fail "$repo has no tag v$ver yet"
[ "$tagged" = "$head" ] || fail "v$ver names $tagged, not HEAD ($head)"
[ "$(shasum -a 256 "$dmg" | awk '{ print $1 }')" = "$(cat "$dmg.sha256")" ] || fail "$dmg changed after the build"
why=$(publish_checked "$repo" "v$ver" "Runon $ver" "$notes" "$dmg" "$dmg.sha256") || fail "$why"
url=https://github.com/$repo/releases/download/v$ver/Runon-$ver.dmg
why=$(wait_for_download "$url" "$(cat "$dmg.sha256")" 20 6) || fail "$why"
echo "publish: Runon $ver is out: https://github.com/$repo/releases/tag/v$ver"
