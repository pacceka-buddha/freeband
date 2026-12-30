#!/bin/bash
# Throwaway: breaks the code once per mistake and says whether a test noticed.
cd ../../.. || exit 1
python3 - <<'PY'
import os, shutil, subprocess, concurrent.futures as cf
A = "ios/Freeband/Band/ActivityFiles.swift"
T = "ios/Freeband/Data/WorkoutTrace.swift"
mistakes = [
    ("walk: wrong group bit", "activity", A, "& 0x8 != 0 else { continue }", "& 0x4 != 0 else { continue }"),
    ("walk: cadence taken for pace", "activity", A, "case 8: layout.pace = at", "case 7: layout.pace = at"),
    ("treadmill v6: pace offset", "activity", A, "record: 12, hr: 1, dm: 2, pace: 10)", "record: 12, hr: 1, dm: 2, pace: 8)"),
    ("heart rate 0 kept", "activity", A, "heartRate: measured(u8(layout.heartRate)),", "heartRate: u8(layout.heartRate),"),
    ("cut walk file accepted", "activity", A, "if layout.mustFill, short || r.remaining > 0 {", "if layout.mustFill, short, r.remaining > 99999 {"),
    ("signature compared in full", "activity", A, "($0 & 0x88) == ($1 & 0x88)", "$0 == $1"),
    ("pauses not broken", "ingest", T, "pauseSeconds: TimeInterval = 3", "pauseSeconds: TimeInterval = 1000"),
    ("pace averaged as time", "ingest", T, "Self.mean(seconds.compactMap { $0.paceSecPerKm }.filter { $0 <= Self.slowestPace }.map { 1000 / Double($0) })\n                    .map { 1000 / $0 }", "Self.mean(seconds.compactMap { $0.paceSecPerKm }.filter { $0 <= Self.slowestPace }.map { Double($0) })"),
    ("tiny last kilometre kept", "ingest", T, "shortestPart = 100.0", "shortestPart = 0.0"),
    ("missing reading does not break the line", "ingest", T, "broken = true\n                    continue", "continue"),
]
F = "../../Freeband"
commands = {
    "activity": ("ios/tests/activity/swift", f"swiftc ../../../Freeband/Band/ActivityFiles.swift \"$PWD/main.swift\" -o /tmp/m%d && /tmp/m%d"),
    "ingest": ("ios/tests/ingest", f"swiftc {F}/Band/ActivityFiles.swift {F}/Analytics/*.swift {F}/Data/IngestMapper.swift {F}/Data/Calibration.swift {F}/Data/WorkoutTrace.swift \"$PWD/main.swift\" -o /tmp/m%d && /tmp/m%d"),
}
def run(i):
    name, harness, path, old, new = mistakes[i]
    root = f"/tmp/mistake{i}"
    shutil.rmtree(root, ignore_errors=True)
    shutil.copytree("ios", root + "/ios")
    with open(os.path.join(root, path), encoding="utf-8", newline="") as f:
        source = f.read().replace("\r\n", "\n")
    if source.count(old) != 1:
        return f"BROKEN CHECK {name}: the text to change is there {source.count(old)} times"
    with open(os.path.join(root, path), "w", encoding="utf-8", newline="\n") as f:
        f.write(source.replace(old, new))
    where, command = commands[harness]
    done = subprocess.run(["bash", "-c", command % (i, i)], cwd=os.path.join(root, where), capture_output=True, text=True)
    text = done.stdout + done.stderr
    fails = [line for line in text.splitlines() if line.startswith("FAIL")]
    if "error:" in text and not fails:
        return f"BROKEN CHECK {name}: did not compile: " + [l for l in text.splitlines() if "error:" in l][0][-200:]
    if done.returncode == 0:
        return f"NOT NOTICED  {name}"
    return f"noticed      {name}: {len(fails)} failing, e.g. {fails[0][:150] if fails else 'exit ' + str(done.returncode)}"
with cf.ThreadPoolExecutor(3) as pool:
    for line in pool.map(run, range(len(mistakes))):
        print("FAIL mistake-check | " + line, flush=True)
PY
exit 1
