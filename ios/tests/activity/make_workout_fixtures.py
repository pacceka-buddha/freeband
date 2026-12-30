#!/usr/bin/env python3
"""Writes fixtures/synthetic_workout_details.json: made-up detail files for every layout in
docs/ACTIVITY.md 6.7.

Standard library only, and apart from activity_ref.py: it packs values into files and puts the
values it packed into the expectations, so neither parser's output is ever copied here.

    python3 make_workout_fixtures.py
"""
import json
import os
import struct
import zlib

TS = 1_760_000_000  # made up


def file_id(subtype, version, ts=TS):
    return struct.pack("<IbBB", ts, 0, version, 0x80 | subtype << 2)


def file(subtype, version, body):
    data = file_id(subtype, version) + b"\0" + body
    return (data + struct.pack("<I", zlib.crc32(data))).hex()


def header(length, count_at, start_at, count, start):
    head = bytearray(b"\x5a" * length)
    if count_at is not None:
        head[count_at:count_at + 4] = struct.pack("<I", count)
    head[start_at:start_at + 4] = struct.pack("<I", start)
    return bytes(head)


def record(length, at, values):
    """`values`: [heart rate, decimetres, seconds per km, 0.1 km/h, kilometre]. Bytes the layout
    does not name are 0xA5, so that a wrong offset shows."""
    hr, dm, pace, speed, km = values
    raw = bytearray(b"\xa5" * length)
    if "hr" in at:
        raw[at["hr"]] = hr or 0
    if "km" in at:
        raw[at["km"]] = 0x80 if km else 0x05
    if "dm" in at:
        raw[at["dm"]] = dm
    if "m" in at:
        raw[at["m"]] = dm // 10
    if "pace" in at:
        raw[at["pace"]:at["pace"] + 2] = struct.pack("<H", pace or 0)
    if "speed" in at:
        raw[at["speed"]:at["speed"] + 2] = struct.pack("<H", speed)
    return bytes(raw)


def expected(at, values):
    """What a reader of the layout gets back: fields the layout has not are null."""
    hr, dm, pace, speed, km = values
    return [hr or None if "hr" in at else None,
            dm if "dm" in at or "m" in at else None,
            pace or None if "pace" in at else None,
            speed if "speed" in at else None,
            bool(km and "km" in at)]


def values(n, seed, metres):
    """n made-up seconds. Heart rate 0 (no reading), pace 0 (standing), distance 0 and a
    kilometre mark turn up among them."""
    out = []
    for i in range(n):
        hr = 0 if i == 2 else 90 + (seed * 7 + i * 3) % 80
        dm = 0 if i == 3 else (20 + i) // 10 * 10 if metres else 11 + (seed + i * 5) % 30
        pace = 0 if i == 3 else 300 + (seed * 11 + i * 13) % 400
        speed = 0 if i == 3 else 180 + (seed + i * 9) % 300
        out.append([hr, dm, pace, speed, i == 4])
    return out


def case(name, subtype, version, signature, head, count_at, start_at, length, at, seed=1, sizes=(6, 4), pause=45):
    body = bytes.fromhex(signature)
    segments = []
    start = TS
    for k, n in enumerate(sizes):
        seconds = values(n, seed + k, "m" in at)
        body += header(head, count_at, start_at, n, start) + b"".join(record(length, at, v) for v in seconds)
        segments.append({"start": start, "records": [expected(at, v) for v in seconds]})
        start += n + pause
    return {
        "name": name, "kind": "file", "synthetic": True, "hex": file(subtype, version, body),
        "expect": {"kind": "workout_details", "crc": {"ok": True},
                   "data": {"version": version, "segments": segments, "truncated_tail": 0}},
    }


def run_walk(version, nibbles):
    """A signature and record layout from one nibble per group."""
    sizes = [1, 1, 1, 1, 1, 4, 1, 1, 2, 2, 2, 2, 2]
    names = {1: "hr", 2: "km", 3: "dm", 8: "pace"}
    size = {5: 5, 8: 7}[version]
    signature = bytearray(size)
    length, at = 0, {}
    for g, nibble in enumerate(nibbles):
        signature[g // 2] |= nibble << (0 if g % 2 else 4)
        if nibble & 8:
            if g in names:
                at[names[g]] = length
            length += sizes[g]
    return signature.hex(), {5: 17, 8: 27}[version], length, at


# name, sport, version, signature, header length, count offset, start offset, record length, offsets
LAYOUTS = [
    ("outdoor walk v9", 0x16, 9, "fffff8bffbbbbf", 27, 4, 8, 25, {"hr": 1}),
    ("treadmill v5, no count", 0x03, 5, "eccc802806", 115, None, 2, 8, {"hr": 1, "dm": 2}),
    ("treadmill v6", 0x03, 6, "ffff8bff", 13, 0, 4, 12, {"hr": 1, "dm": 2, "pace": 10}),
    ("treadmill v9", 0x03, 9, "ffff8bffbbbf", 19, 0, 4, 18, {"hr": 1, "dm": 2, "pace": 10}),
    ("indoor cycling v6", 0x07, 6, "dfbbbbbf", 13, 0, 4, 9, {"hr": 1}),
    ("free training v3", 0x08, 3, "ffbb", 9, 0, 4, 4, {"hr": 0}),
    ("free training v4", 0x08, 4, "ffbb", 13, 0, 4, 4, {"hr": 0}),
    ("elliptical v3", 0x0B, 3, "ffff", 9, 0, 4, 3, {"hr": 1}),
    ("rowing v4", 0x0D, 4, "ffff", 13, 0, 4, 3, {"hr": 0}),
    ("outdoor cycling v3", 0x17, 3, "dfcffb", 17, 4, 8, 7, {"hr": 1, "m": 3, "speed": 4}),
    ("outdoor cycling v5", 0x17, 5, "dfcffb", 23, 4, 8, 7, {"hr": 1, "m": 3, "speed": 4}),
]


def cases():
    out = []
    for seed, (name, subtype, version, sig, head, count_at, start_at, length, at) in enumerate(LAYOUTS):
        sizes = (7,) if count_at is None else (6, 4)
        out.append(case(f"details: {name}", subtype, version, sig, head, count_at, start_at, length, at, seed, sizes))

    # Walk and run: the record is what the signature says. All v5 groups; without the groups of
    # unknown use; v8 with the four at the end; without a pace or a distance.
    for name, version, nibbles in [
        ("walk v5, every group", 5, [0xB, 0xF, 0x8, 0xB, 0xF, 0xA, 0x8, 0xF, 0xB]),
        ("walk v5, without groups 4 to 6", 5, [0xB, 0xF, 0x8, 0xB, 0x3, 0x0, 0x0, 0xF, 0xB]),
        ("walk v8, thirteen groups", 8, [0xF, 0xF, 0x8, 0xF, 0xF, 0xF, 0xF, 0xF, 0xF, 0x8, 0xF, 0x8, 0xF]),
        ("walk v8, heart rate only", 8, [0x7, 0xF, 0x0, 0x7, 0x0, 0x0, 0x0, 0x0, 0x7, 0x0, 0x0, 0x0, 0x0]),
    ]:
        sig, head, length, at = run_walk(version, nibbles)
        out.append(case(f"details: {name}", 0x16, version, sig, head, 4, 8, length, at, seed=len(out)))

    # The other three bits of each nibble may differ.
    sig = bytes(b ^ 0x22 for b in bytes.fromhex("dfbbbbbf")).hex()
    out.append(case("details: signature with other low bits", 0x07, 6, sig, 13, 0, 4, 9, {"hr": 1}))

    def raw_file(name, subtype, version, body, **expect):
        entry = {"name": name, "kind": "file", "synthetic": True, "hex": file(subtype, version, body)}
        if expect.get("error"):
            entry["expect_error"] = True
        else:
            entry["expect"] = {"kind": "workout_details", "data": expect["data"]}
        return entry

    def segment(count, start, seconds, at={"hr": 1}, length=9):
        return header(13, 0, 4, count, start) + b"".join(record(length, at, v) for v in seconds)

    bike = bytes.fromhex("dfbbbbbf")
    seconds = values(5, 3, False)
    want = [expected({"hr": 1}, v) for v in seconds]
    whole = bike + segment(5, TS, seconds)
    one = {"version": 6, "segments": [{"start": TS, "records": want}]}
    out.append(raw_file("details: cut inside a record", 0x07, 6, bike + segment(8, TS, seconds) + b"\x01\x02\x03",
                        data={**one, "truncated_tail": 3}))
    out.append(raw_file("details: cut inside the next header", 0x07, 6, whole + b"\x04\0\0\0\x05",
                        data={**one, "truncated_tail": 5}))
    out.append(raw_file("details: next segment from another year", 0x07, 6, whole + segment(1, TS - 40_000_000, seconds[:1]),
                        data={**one, "truncated_tail": 22}))
    out.append(raw_file("details: a segment without records", 0x07, 6, whole + segment(0, TS + 60, []),
                        data={"version": 6, "segments": [{"start": TS, "records": want}, {"start": TS + 60, "records": []}],
                              "truncated_tail": 0}))
    out.append(raw_file("details: first segment from another year", 0x07, 6,
                        bike + segment(5, TS + 40_000_000, seconds), error=True))
    sig, head, length, at = run_walk(8, [0xF] * 4 + [0x0] * 9)
    walk = bytes.fromhex(sig) + header(head, 4, 8, 3, TS) + b"".join(record(length, at, v) for v in values(3, 2, False))
    out.append(raw_file("details: walk cut inside a record", 0x16, 8, walk[:-1], error=True))
    out.append(raw_file("details: walk with a byte left over", 0x16, 8, walk + b"\0", error=True))
    out.append(raw_file("details: walk signature without a group", 0x16, 8, bytes(7) + walk[7:], error=True))
    out.append(raw_file("details: walk signature cut off", 0x16, 8, walk[:4], error=True))
    out.append(raw_file("details: walk v4, not read", 0x16, 4, walk, error=True))
    out.append(raw_file("details: unknown signature", 0x07, 6, bytes.fromhex("ccccc0") + whole[4:], data=None))
    out.append(raw_file("details: treadmill v5 signature must match in every bit", 0x03, 5,
                        bytes.fromhex("eccc802804") + header(115, None, 2, 1, TS) + record(8, {"hr": 1, "dm": 2}, seconds[0]),
                        data=None))
    out.append(raw_file("details: pool swimming has no layout", 0x09, 6, whole, data=None))
    return out


def main():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "synthetic_workout_details.json")
    suite = {"source": "made up from the layouts in docs/ACTIVITY.md 6.7 by make_workout_fixtures.py", "cases": cases()}
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        json.dump(suite, fh, indent=1)
        fh.write("\n")
    print(f"{len(suite['cases'])} cases -> {path}")


if __name__ == "__main__":
    main()
