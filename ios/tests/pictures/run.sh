#!/bin/bash
# Throwaway: store mistakes, then pictures of the workout page, into one HTML report.
cd ../.. || exit 1
ios=$PWD
report=${BITRISE_HTML_REPORT_DIR:-/tmp/report}/workout
mkdir -p "$report"
log=$report/mistakes.txt
: > "$log"
# The store harness, once per mistake.
python3 - "$log" <<'PY'
import os, shutil, subprocess, sys
mistakes = [
    ("join without the sport", "Freeband/Data/Models.swift", "$0.ts == start && $0.subtype == subtype && $0.type == 1", "$0.ts == start && $0.type == 1"),
    ("parser version not raised", "Freeband/Data/ActivityIngest.swift", "static let parserVersion = 7", "static let parserVersion = 6"),
    ("oldest file wins", "Freeband/Data/Models.swift", "sortBy: [SortDescriptor(\\.fetchedAt, order: .reverse)])", "sortBy: [SortDescriptor(\\.fetchedAt)])"),
]
command = "F=../../../Freeband && swiftc -D DEBUG stub.swift $F/Band/ActivityFiles.swift $F/Analytics/*.swift $F/Data/*.swift $F/App/DemoData.swift imports.swift backup.swift main.swift -o /tmp/sm%d && /tmp/sm%d \"$OLDPWD\""
with open(sys.argv[1], "a") as out:
    for i, (name, path, old, new) in enumerate(mistakes):
        root = f"/tmp/smistake{i}"
        shutil.rmtree(root, ignore_errors=True)
        shutil.copytree(".", root + "/ios", ignore=shutil.ignore_patterns("build", "*.xcodeproj"))
        source = open(os.path.join(root, "ios", path), encoding="utf-8").read()
        if source.count(old) != 1:
            out.write(f"BROKEN CHECK {name}: the text to change is there {source.count(old)} times\n")
            continue
        open(os.path.join(root, "ios", path), "w", encoding="utf-8").write(source.replace(old, new))
        fixtures = os.path.join(root, "ios/tests/activity/fixtures")
        done = subprocess.run(["bash", "-c", command.replace("\"$OLDPWD\"", fixtures) % (i, i)],
                              cwd=os.path.join(root, "ios/tests/ingest/store"), capture_output=True, text=True)
        text = done.stdout + done.stderr
        fails = [line for line in text.splitlines() if line.startswith("FAIL")]
        if done.returncode == 0:
            out.write(f"NOT NOTICED  {name}\n")
        elif fails:
            out.write(f"noticed      {name}: {len(fails)} failing, e.g. {fails[0][:150]}\n")
        else:
            out.write(f"BROKEN CHECK {name}: " + text[-400:] + "\n")
        out.flush()
PY
# Pictures.
xcodegen generate > /dev/null || exit 1
dev=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
r=sorted(k for k in d if 'iOS' in k and any('iPhone' in x['name'] for x in d[k]))[-1]
print([x['udid'] for x in d[r] if 'iPhone' in x['name']][0])")
echo "simulator [$dev]" >> "$log"
xcrun simctl boot "$dev" 2>/dev/null
xcrun simctl bootstatus "$dev" -b > /dev/null 2>&1
xcodebuild -project Freeband.xcodeproj -scheme Freeband -destination "platform=iOS Simulator,id=$dev" -derivedDataPath /tmp/picdd CODE_SIGN_IDENTITY=- build > /tmp/picbuild.txt 2>&1 || { grep -E "error:" /tmp/picbuild.txt | sort -u | head -20 >> "$log"; }
grep -E "warning:.*(Workout|DemoData|ActivityFiles|Models)" /tmp/picbuild.txt | sed 's/.*Freeband\//Freeband\//' | sort -u | head -20 >> "$log"
app=$(find /tmp/picdd/Build/Products -maxdepth 2 -name Freeband.app | head -1)
xcrun simctl install "$dev" "$app"
xcrun simctl status_bar "$dev" override --time 9:41 2>/dev/null
pictures=()
shot() { # name, appearance, text size, language, then launch arguments
  name=$1; look=$2; size=$3; lang=$4; shift 4
  xcrun simctl terminate "$dev" dev.cobanov.freeband 2>/dev/null
  xcrun simctl ui "$dev" appearance "$look"
  xcrun simctl ui "$dev" content_size "$size"
  locale=en_GB; [ "$lang" = tr ] && locale=tr_TR
  xcrun simctl launch "$dev" dev.cobanov.freeband -freeband-demo full -AppleLanguages "($lang)" -AppleLocale $locale "$@" > /dev/null
  sleep 12
  xcrun simctl io "$dev" screenshot /tmp/full.png > /dev/null 2>&1
  sips -Z 1100 /tmp/full.png --out "$report/$name.png" > /dev/null
  pictures+=("$name")
}
shot 01-light          light large en -freeband-workout 0 -units metric
shot 02-pace           light large en -freeband-workout 0 -units metric -freeband-anchor 0.55
shot 03-kilometres     light large en -freeband-workout 0 -units metric -freeband-anchor 0.85
shot 04-without        dark  large en -freeband-workout 1 -units metric
shot 05-dark-picked    dark  large tr -freeband-workout 0 -freeband-pick 1 -freeband-anchor 0.55
shot 06-turkish-low    dark  large tr -freeband-workout 0 -freeband-anchor 0.85
shot 07-big-pace       light accessibility-large en -freeband-workout 0 -freeband-pick 1 -units imperial -freeband-anchor 0.5
shot 08-big-km         light accessibility-large en -freeband-workout 0 -units imperial -freeband-anchor 0.8
shot 09-miles-pace     light large en -freeband-workout 0 -units imperial -freeband-anchor 0.55
shot 10-miles-km       light large en -freeband-workout 0 -units imperial -freeband-anchor 0.85
xcrun simctl shutdown "$dev"
{
  echo '<!doctype html><meta charset="utf-8"><title>Workout page</title><body style="margin:8px;font:14px sans-serif">'
  echo '<pre style="white-space:pre-wrap">'; sed 's/&/\&amp;/g; s/</\&lt;/g' "$log"; echo '</pre>'
  echo '<div style="display:flex;flex-wrap:wrap;gap:8px">'
  for p in "${pictures[@]}"; do
    echo "<figure style='margin:0'><img style='width:300px;border:1px solid #888' src='data:image/png;base64,$(base64 -i "$report/$p.png" | tr -d '\n')'><figcaption>$p</figcaption></figure>"
  done
  echo '</div>'
} > "$report/index.html"
cat "$log"
