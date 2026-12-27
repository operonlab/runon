#!/bin/bash
# Builds a release in a clean checkout: tests, then dist/Runon-<version>.dmg and its .sha256.
# CHANGELOG.md needs a dated entry for <version> and nothing left under [Unreleased].
# scripts/publish.sh then puts it on GitHub.
set -u
fail() { echo "release: $*" >&2; exit 1; }
cd "$(dirname "$0")/.." || exit 1
ver=${1:-}
[ -n "$ver" ] || fail "usage: scripts/release.sh <version>"
source scripts/release-lib.sh || fail "cannot read release-lib.sh"
why=$(changelog_ready CHANGELOG.md "$ver") || fail "$why"
[ -z "$(git status --porcelain)" ] || fail "uncommitted or untracked files"
"${RUNON_PYTHON:-python3}" -I scripts/i18n-check.py --strict || fail "translations are not complete"
scripts/test.sh || fail "tests failed"
rm -f dist/built-from
# Users' permissions hang on this certificate, so a release never goes out with another one.
[ -z "${RUNON_SIGN_IDENTITY:-}" ] || fail "RUNON_SIGN_IDENTITY is set; a release uses the release certificate"
scripts/make-app.sh "$ver" || fail "build failed"
req=$(codesign -d -r- dist/Runon.app 2>&1)
case "$req" in
  *'identifier "com.operonlab.runon"'*'certificate root = H"039a1b01f088e5045d56d7548ca660f69c0da140"'*) ;;
  *) fail "signed with another certificate; users would have to grant everything again: $req" ;;
esac
git rev-parse HEAD > dist/built-from
