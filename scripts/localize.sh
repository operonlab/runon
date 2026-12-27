#!/bin/bash
# Compiles the translations into <Resources folder>/<language>.lproj. Called by make-app.sh.
set -eu
res=$1
py=${RUNON_PYTHON:-python3}
xcrun xcstringstool compile Localization/Localizable.xcstrings --output-directory "$res"
"$py" -I scripts/i18n-source-table.py Localization/Localizable.xcstrings "$res"
"$py" -I - "$res" <<'PY'
import json, pathlib, sys
for language, rows in json.loads(pathlib.Path("Localization/InfoPlist.json").read_text("utf-8")).items():
    folder = pathlib.Path(sys.argv[1]) / f"{language}.lproj"
    folder.mkdir(parents=True, exist_ok=True)
    text = "".join(f'"{key}" = "{value}";\n' for key, value in rows.items())
    (folder / "InfoPlist.strings").write_text(text, "utf-8")
PY
for language in en zh-Hant ja ko; do
  plutil -lint -s "$res/$language.lproj/Localizable.strings" "$res/$language.lproj/InfoPlist.strings"
done
