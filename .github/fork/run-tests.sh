#!/bin/bash
# run-tests.sh linux|mac: runs the test commands from the Tests section of the branch's own
# AGENTS.md, side by side, so a branch that changes a command is tested with its version.
# Linux machines start at once and Macs are scarce, so the sets that need nothing from Apple run
# on Linux. Everything else, new sets included, runs on the Mac.
set -uo pipefail
where=$1
section=$(awk '/^## /{on = ($0 ~ /^## Tests/)} on' AGENTS.md | tr -d '\r')
commands=() total=0
while IFS= read -r line; do
  total=$((total + 1))
  case "$(cut -d' ' -f2 <<< "$line")" in
    ios/tests/activity | ios/tests/activity/swift | ios/tests/ingest | ios/tests/analytics) home=linux ;;
    *) home=mac ;;
  esac
  # The full path to main.swift: on macOS 26 the tests lose their fixtures folder when it is relative.
  if [ "$home" = "$where" ]; then commands+=("${line/ main.swift / \"\$PWD/main.swift\" }"); fi
done < <(grep '^cd ios/tests/' <<< "$section")
# Six on 2026-12-23. Fewer means the section was rewritten and tests would be skipped unnoticed.
[ "$total" -ge 6 ] || { echo "Found only $total test commands in AGENTS.md"; exit 1; }
[ "${#commands[@]}" -gt 0 ] || { echo "No tests for $where"; exit 1; }
out=$(mktemp -d) pids=()
for i in "${!commands[@]}"; do
  bash -o pipefail -c "${commands[$i]}" > "$out/$i" 2>&1 &
  pids+=("$!")
done
bad=0
for i in "${!commands[@]}"; do
  if wait "${pids[$i]}"; then result=PASSED; lines=3; else result=FAILED; lines=60; bad=1; fi
  echo "== $result: $(cut -d' ' -f2 <<< "${commands[$i]}")"
  [ "$result" = PASSED ] || grep -E "error:|FAIL" "$out/$i" | head -20
  tail -"$lines" "$out/$i"
done
exit "$bad"
