#!/bin/sh
# Opens a store made with the models from before the Apple Health export: the same ones without the
# columns that start with healthExport.
set -eu
cd "$(dirname "$0")"
F=../../../Freeband
tmp=$(mktemp -d /tmp/freeband-migration.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
grep -v 'var healthExport' $F/Data/Models.swift > "$tmp/Models.swift"
shared="../../ingest/store/stub.swift $F/Band/ActivityFiles.swift $F/Data/HealthModels.swift $F/Data/IngestMapper.swift $F/Data/Calibration.swift $F/Data/MiFitnessExport.swift"
swiftc -parse-as-library -D OLD $shared $F/Analytics/*.swift "$tmp/Models.swift" main.swift -o "$tmp/old"
swiftc -parse-as-library $shared $F/Analytics/*.swift $F/Data/Models.swift $F/Data/HealthExportModels.swift main.swift -o "$tmp/new"
"$tmp/old" "$tmp/store.sqlite"
"$tmp/new" "$tmp/store.sqlite"
