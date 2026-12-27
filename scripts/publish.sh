#!/bin/bash
# Publishes the disk image scripts/release.sh built, as a draft first, public only once GitHub's digest of
# each file equals the local one.   scripts/publish.sh <version> <notes.md>
# Then moves the Homebrew cask (operonlab/homebrew-tap, Casks/runon.rb) to it, once the download works.
# RELEASE_TRAILER, if set, is appended to the cask's commit message.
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

tap=operonlab/homebrew-tap
work=$(mktemp -d "${TMPDIR:-/tmp}/runon-publish.XXXXXX") || fail "cannot make a work folder"
trap 'rm -rf "$work"' EXIT
gh repo clone "$tap" "$work/tap" -- -q || fail "cannot clone $tap"
mkdir -p "$work/tap/Casks"
cat > "$work/tap/Casks/runon.rb" <<EOF
cask "runon" do
  version "$ver"
  sha256 "$(cat "$dmg.sha256")"

  url "https://github.com/$repo/releases/download/v#{version}/Runon-#{version}.dmg"
  name "Runon"
  desc "Dictation that stays on and types where the cursor is"
  homepage "https://github.com/$repo"

  depends_on arch: :arm64
  depends_on macos: :golden_gate

  app "Runon.app"

  # Signed with Runon's own certificate but not notarized: without this, Gatekeeper refuses to open the
  # downloaded app. The signature stays, and it is what keeps the privacy grants across updates.
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/Runon.app"]
  end

  uninstall quit: "com.operonlab.runon"

  # The dictionary and the journal of what was dictated go too.
  zap trash: [
    "~/Library/Application Support/Runon",
    "~/Library/Logs/Runon",
    "~/Library/Preferences/com.operonlab.runon.plist",
  ]

  caveats <<~EOS
    Open Runon and press Option-Z. It asks for the microphone and shows how to
    allow Accessibility. Updates keep these grants.
  EOS
end
EOF
git -C "$work/tap" add Casks/runon.rb
if git -C "$work/tap" diff --cached --quiet; then
  echo "publish: the cask already points at $ver"
else
  message="runon $ver"
  [ -z "${RELEASE_TRAILER:-}" ] || message="$message"$'\n\n'"$RELEASE_TRAILER"
  git -C "$work/tap" -c user.name=operonlab -c user.email=noreply@operonlab.invalid \
    commit -q -m "$message" || fail "cannot commit the cask"
  git -C "$work/tap" push -q origin HEAD || fail "push to $tap failed; run this again"
fi
echo "publish: Runon $ver is out: https://github.com/$repo/releases/tag/v$ver"
echo "  brew install --cask operonlab/tap/runon   (later: brew update && brew upgrade --cask runon)"
