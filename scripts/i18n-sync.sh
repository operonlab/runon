#!/bin/bash
# Collects every localizable string the code uses into Localization/Localizable.xcstrings: new keys are
# added, keys no longer in the code are marked stale, translations are kept. The compiler lists the keys,
# so nothing is parsed by hand. Both the app and RunonCore are covered: many messages live in the latter.
set -u
source "$(dirname "$0")/env.sh" || exit 1
catalog=Localization/Localizable.xcstrings
# Its own build folder, started empty: a source the build skips would have no list.
rm -rf .build/i18n
out="$PWD/.build/i18n/stringsdata"
mkdir -p "$out" Localization || exit 1
[ -f "$catalog" ] || echo '{"sourceLanguage":"zh-Hant","strings":{},"version":"1.0"}' > "$catalog"
if ! swift build --build-path .build/i18n --product Runon --disable-sandbox --cache-path .build/cache -j 4 \
  -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$out" \
  > .build/i18n.log 2>&1; then
  tail -30 .build/i18n.log >&2
  exit 1
fi
args=()
for source in Sources/*/*.swift; do
  list="$out/$(basename "$source" .swift).stringsdata"
  [ -f "$list" ] || { echo "i18n-sync: no key list for $source" >&2; exit 1; }
  args+=(--stringsdata "$list")
done
xcrun xcstringstool sync "$catalog" "${args[@]}" || exit 1
echo "synced $((${#args[@]} / 2)) files into $catalog"
