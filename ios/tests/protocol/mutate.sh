#!/bin/bash
# Throwaway: the tests as they are, then with one mistake at a time put into the code.
B=../../Freeband
rm -rf /tmp/mut; mkdir -p /tmp/mut
one() { # name, file under Freeband, old, new
  d=/tmp/mut/$1; mkdir -p $d; cp -R $B $d/F; F=$d/F
  if [ -n "$2" ]; then
    python3 - "$F/$2" "$3" "$4" <<'P' || { echo "$1: PATTERN NOT FOUND" > $d/line; return; }
import sys
p,a,b=sys.argv[1:]
s=open(p).read()
assert s.count(a)==1
open(p,'w').write(s.replace(a,b))
P
  fi
  if ! swiftc $F/Band/MiProtocol.swift $F/Band/MiProtocolV1.swift $F/Band/MiBind.swift $F/Band/BandExchange.swift $F/Band/MiWatchFaces.swift $F/Band/MiAlarms.swift $F/Band/MiWeather.swift $F/Weather/*.swift $F/Band/FileUpload.swift $F/Band/BandInstall.swift $F/Band/RpkFile.swift $F/Band/MiApps.swift $F/Data/ZipArchive.swift $F/Band/WatchFaceFile.swift "$PWD/main.swift" -o $d/t > $d/build 2>&1; then
    echo "$1: DOES NOT BUILD $(grep -m3 error: $d/build)" > $d/line; return; fi
  TZ=UTC $d/t 2>/dev/null | python3 check_vectors.py > $d/out 2>&1; code=$?
  echo "$1: exit $code, $(grep -c '^OK' $d/out) right, wrong: $(grep '^FAIL' $d/out | sed 's/^FAIL *//' | head -4 | tr '\n' ' ')($(grep -c '^FAIL' $d/out))" > $d/line
}
W=Band/WatchFaceFile.swift; M=Band/MiWatchFaces.swift; I=Band/BandInstall.swift
one m00-unchanged "" "" "" &
one m01-shape-3-percent $W "<= 0.02" "<= 0.03" &
one m02-any-width $W "guard size.width <= screen.width, " "guard " &
one m03-two-magic-bytes $W "bytes.starts(with: [0x5A, 0xA5, 0x34, 0x12])" "bytes.starts(with: [0x5A, 0xA5])" &
one m04-id-elsewhere $W "bytes[0x28 ..< 0x68]" "bytes[0x29 ..< 0x68]" &
wait
one m05-version-elsewhere $W "at: 4, 4)" "at: 8, 4)" &
one m06-no-version $M "info.varint(3, UInt64(file.version))" "info.varint(3, 0)" &
one m07-in-use-fails $M "code == 2 || code == 3" "code == 2" &
one m08-any-face-verdict $M "result.blobs[1] == Data(id.utf8),
              let code" "let code" &
one m09-compressed-goes-on $M "reply.varints[3, default: 0] == 0," "" &
wait
one m10-was-there-counts $M "before?.contains { \$0.id == id } == false" "before != nil" &
one m11-lost-is-failure $I "case let stop?: if !report.allSent { return .stopped(stop) }" "case let stop?: return .stopped(stop)" &
one m12-any-bin $W "let found = root.isEmpty ? all : root" "let found = all" &
one m13-first-of-several $W "guard found.count == 1 else" "guard found.count >= 1 else" &
wait
one m14-missing-is-installed $I "return listed ? .installed : .reportedMissing" "return listed ? .installed : .installed" &
one m15-app-type $M "static let fileType: UInt8 = 16" "static let fileType: UInt8 = 64" &
one m16-verdict-subtype $M "resultSubtype: 5" "resultSubtype: 6" &
one m17-english-only $W "language.hasPrefix(\"tr\") ? 12 : 0" "0" &
wait
for f in /tmp/mut/*/line; do cat $f; done
exit 1
