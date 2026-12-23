"""The Mi Fitness data copy, read a second time in Python (docs/MIFITNESS-EXPORT.md).

    python3 mifitness_ref.py make DIR          made-up copies to test with (needs `zip`)
    /tmp/mifitness DIR | python3 mifitness_ref.py check DIR
                                               compares what the app's code read with this file's reading
    python3 -I mifitness_ref.py report DIR     a real copy, unzipped: counts only, no values

Every row `make` writes is invented. A real copy is health data and never goes into the repo.
"""
import bisect
import collections
import csv
import glob
import json
import os
import random
import subprocess
import sys

DAY = 86400
FITNESS, DAILY, SPORT = "hlth_center_fitness_data.csv", "hlth_center_aggregated_fitness_data.csv", "hlth_center_sport_record.csv"
PASSWORD = "made-up 42"
csv.field_size_limit(1 << 30)


# --- reading -----------------------------------------------------------------------------------

def table(folder, name):
    for path in glob.glob(os.path.join(folder, "*" + name)):
        with open(path, encoding="utf-8-sig", newline="") as f:
            yield from csv.DictReader(f)


def valid_time(t):
    return 1262304000 <= t < 4102444800


def positive(value):
    return value if value and value > 0 else None


def whole(value):
    value = positive(value)
    return int(value + 0.5) if value else None


def pulse(value):
    return value if value is not None and 30 <= value <= 220 else None


SPORTS = {"outdoor_walking": "outdoor_walking", "indoor_running": "treadmill", "indoor_riding": "indoor_cycling",
          "spinning_bike": "indoor_cycling", "free_training": "freestyle"}
PROTO = {1: "outdoor_running", 2: "outdoor_walking", 22: "outdoor_walking", 3: "treadmill", 6: "outdoor_cycling",
         23: "outdoor_cycling", 7: "indoor_cycling", 11: "elliptical", 13: "rowing", 16: "hiit"}
STAGE = {2: "deep", 3: "light", 4: "rem", 5: "awake"}


def read(folder):
    offsets, nights, resting, reports = {}, {}, {}, collections.defaultdict(dict)
    minutes = {"steps": {}, "distance": {}, "kcal": {}, "hr": {}}
    workouts = {}
    bad = 0

    def keep(name, minute, value):
        minutes[name][minute] = max(value, minutes[name].get(minute, 0))

    def number(value):
        return isinstance(value, (int, float)) and not isinstance(value, bool)

    for row in table(folder, FITNESS):
        key = row["Key"]
        if key not in ("steps", "calories", "heart_rate", "sleep", "resting_heart_rate", "max_heart_rate", "min_heart_rate"):
            continue
        try:
            v = json.loads(row["Value"])
            t = int(row["Time"])
            if key in ("max_heart_rate", "min_heart_rate"):
                offsets[v["time"]] = v["timezone"] * 15
                continue
            if not valid_time(t):
                raise ValueError
            if key == "steps":
                keep("steps", t // 60, v["steps"])
                keep("distance", t // 60, v["distance"])
            elif key == "calories":
                keep("kcal", t // 60, v["calories"])
            elif key == "heart_rate":
                keep("hr", t // 60, v["bpm"])
            elif key == "resting_heart_rate":
                resting[v["date_time"] // DAY] = v["bpm"]
            else:
                offsets[v["wake_up_time"]] = v["timezone"] * 15
                if v["wake_up_time"] > nights.get(v["bedtime"], {"wake_up_time": 0})["wake_up_time"]:
                    nights[v["bedtime"]] = v
        except (ValueError, KeyError, TypeError):
            bad += 1
    for row in table(folder, DAILY):
        if row["Tag"] == "daily_report" and row["Key"] in ("steps", "calories", "heart_rate"):
            reports[int(row["Time"]) // DAY][row["Key"]] = json.loads(row["Value"])
    for row in table(folder, SPORT):
        v = json.loads(row["Value"])
        offsets[v["start_time"]] = v["timezone"] * 15
        workouts[v["start_time"]] = (row["Key"], v)

    times = sorted(offsets)

    def offset(t):
        return offsets[times[max(bisect.bisect_right(times, t) - 1, 0)]]

    # The offset of a minute is the one in use at the start of its quarter hour.
    days = collections.defaultdict(lambda: {"tz": None, "minutes": {}, "summary": None, "sleeps": [], "workouts": []})
    for i, name in enumerate(("steps", "distance", "kcal", "hr")):
        for minute, value in sorted(minutes[name].items()):
            local = minute + offset(minute // 15 * 900)
            slot = days[local // 1440]["minutes"].setdefault(local % 1440, [None] * 4)
            slot[i] = value if slot[i] is None or name == "hr" else slot[i] + value
    last = {}
    for minute in sorted(set().union(*(minutes[n] for n in minutes))):
        shift = offset(minute // 15 * 900)
        last[(minute + shift) // 1440] = shift
    for bed, v in sorted(nights.items()):
        day = (v["wake_up_time"] + v["timezone"] * 900) // DAY
        staged = v["has_stage"]
        span = v["wake_up_time"] - bed
        hour = (bed + v["timezone"] * 900) % DAY // 3600
        beats = [minutes["hr"].get(m, 0) for m in range(bed // 60, -(-v["wake_up_time"] // 60))]
        days[day]["sleeps"].append({
            "id": f"mifitness-sleep-{bed}", "bed": bed, "wake": v["wake_up_time"], "tz": v["timezone"] * 15,
            "deep": v["sleep_deep_duration"] if staged else None, "light": v["sleep_light_duration"] if staged else None,
            "rem": v["sleep_rem_duration"] if staged and v["has_rem"] else None, "awake": v["sleep_awake_duration"] if staged else None,
            "wakings": v["awake_count"] if staged else None, "nap": 10 <= hour < 20 and span < 3 * 3600,
            "segments": [[i["start_time"], (i["end_time"] - i["start_time"]) // 60, STAGE[i["state"]]] for i in v["items"]],
            "hr": beats if any(beats) else []})
    for start, (key, v) in sorted(workouts.items()):
        end = v["end_time"] if v["end_time"] > start else start + v["duration"]
        proto = v["proto_type"]
        days[(start + v["timezone"] * 900) // DAY]["workouts"].append({
            "id": f"mifitness-workout-{start}", "sport": SPORTS.get(key) or PROTO.get(proto, key), "start": start, "end": end,
            "tz": v["timezone"] * 15, "active": v["duration"], "distance": whole(v.get("corrected_distance")) or whole(v.get("distance")),
            "steps": whole(v.get("steps")), "kcal": whole(v.get("calories")), "total": whole(v.get("total_cal")),
            "hr": [whole(v.get(k)) for k in ("avg_hrm", "max_hrm", "min_hrm")], "pace": [whole(v.get(k)) for k in ("avg_pace", "max_pace")],
            "speed": [positive(v.get(k)) for k in ("avg_speed", "max_speed")], "effect": [positive(v.get(k)) for k in ("train_effect", "anaerobic_train_effect")],
            "vo2": whole(v.get("vo2_max")), "recovery": whole(v.get("recover_time")), "load": whole(v.get("train_load"))})

    matching = 0
    for index in set(days) | set(reports) | set(resting):
        day, report = days[index], reports.get(index, {})
        slots = [day["minutes"][m] for m in sorted(day["minutes"])]
        total = [sum(s[i] for s in slots if s[i] is not None) if any(s[i] is not None for s in slots) else None for i in range(3)]
        beats = [s[3] for s in slots if s[3] is not None]
        heart = report.get("heart_rate", {})
        first = (day["sleeps"] + day["workouts"] + [None])[0]
        day["tz"] = last.get(index, first["tz"] if first else offset(index * DAY))
        day["summary"] = {
            "steps": report["steps"]["steps"] if "steps" in report else total[0],
            "kcal": report["calories"]["calories"] if "calories" in report else total[2],
            "resting": resting.get(index, pulse(heart.get("avg_rhr"))),
            "hr": [pulse(heart.get("avg_hr")) or (int(sum(beats) / len(beats) + 0.5) if beats else None),
                   pulse(heart.get("max_hr")) or max(beats, default=None), pulse(heart.get("min_hr")) or min(beats, default=None)]}
        if "steps" in report:
            matching += report["steps"]["steps"] == (total[0] or 0)
    return {"days": {str(k): v for k, v in days.items()}, "bad": bad,
            "reported": sum("steps" in r for r in reports.values()), "matching": matching}


# --- made-up copies ----------------------------------------------------------------------------

def make(folder):
    rng = random.Random(20261224)
    first = 1767225600 // DAY  # 2026-01-01
    fitness, daily, sport = [], [], []

    def add(rows, *fields, value):
        rows.append([*fields[:-1], fields[-1], json.dumps(value, separators=(",", ":"))])

    for n in range(12):
        index = first + n
        # Ten days at +5:30, then +1:00. The clock goes back at 18:00 on the tenth, so 13:30 to 16:30
        # of that day comes twice.
        quarters = 22 if n < 10 else 4
        midnight = index * DAY - quarters * 900
        wake = midnight + (6 * 60 + rng.randrange(0, 90)) * 60
        bed = wake - (rng.randrange(330, 520)) * 60
        add(fitness, "max_heart_rate", midnight + 3 * 60, value={"bpm": 150, "date_time": index * DAY, "time": midnight + 3 * 60, "timezone": quarters})
        if n == 9:
            add(fitness, "min_heart_rate", midnight + 1080 * 60, value={"bpm": 50, "date_time": index * DAY, "time": midnight + 1080 * 60, "timezone": 4})
        steps = kcal = 0
        beats = []
        for m in range(0, 1440):
            t = midnight + m * 60
            if n == 9 and m >= 1260:  # the band is off until the next day
                break
            asleep = bed <= t < wake
            if rng.random() < (0.7 if asleep else 0.3):
                bpm = rng.randrange(48, 60) if asleep else rng.randrange(62, 140)
                beats.append(bpm)
                add(fitness, "heart_rate", t, value={"time": t, "bpm": bpm, "type": 0})
            if not asleep and rng.random() < 0.2:
                s = rng.randrange(1, 170)
                steps += s
                add(fitness, "steps", t, value={"time": t, "steps": s, "distance": s * 7 // 10, "calories": s // 20})
                if s >= 20:
                    kcal += s // 20
                    add(fitness, "calories", t, value={"time": t, "calories": s // 20})
        if n != 6:  # one day Xiaomi has no report for
            add(daily, "daily_report", "steps", index * DAY, value={"steps": steps + (300 if n == 4 else 0), "distance": 1, "calories": 1, "goal": 8000})
            add(daily, "daily_report", "calories", index * DAY, value={"calories": kcal, "goal": 500})
            add(daily, "daily_report", "heart_rate", index * DAY, value={
                "avg_hr": round(sum(beats) / len(beats)), "max_hr": max(beats), "min_hr": min(beats), "avg_rhr": 0 if n == 2 else 57 + n % 3,
                "latest_hr": {"bpm": 71, "time": midnight + 9}})
        add(daily, "daily_mark", "steps", index * DAY, value={"has_data": True})
        if n % 4 != 2:
            add(fitness, "resting_heart_rate", index * DAY, value={"bpm": 57 + n % 3, "date_time": index * DAY})

        # The night: whole, without REM (days 3 to 5), and on day 7 without any stages.
        has_rem, has_stage = n not in (3, 4, 5), n != 7
        items, at = [], bed
        while has_stage and at < wake:
            state = rng.choice([2, 3, 3, 4, 5] if has_rem else [2, 3, 3, 5])
            end = min(at + rng.randrange(5, 60) * 60, wake)
            items.append({"start_time": at, "end_time": end, "state": state})
            at = end
        spent = collections.Counter()
        for i in items:
            spent[i["state"]] += (i["end_time"] - i["start_time"]) // 60
        night = {"bedtime": bed, "wake_up_time": wake, "timezone": quarters, "has_stage": has_stage, "has_rem": has_rem and has_stage,
                 "sleep_deep_duration": spent[2], "sleep_light_duration": spent[3], "sleep_rem_duration": spent[4],
                 "sleep_awake_duration": spent[5], "awake_count": sum(i["state"] == 5 for i in items), "version": 4,
                 "duration": spent[2] + spent[3] + spent[4] if has_stage else (wake - bed) // 60, "items": items, "avg_hr": 52}
        add(fitness, "sleep", wake, value=night)
        if n == 1:  # the unfinished copy of the same night
            add(fitness, "sleep", wake - 3600, value={**night, "wake_up_time": wake - 3600, "is_uncomplete": True,
                                                      "items": [i for i in items if i["end_time"] <= wake - 3600]})
        if n == 5:  # a nap at 14:00
            nap = midnight + 14 * 3600
            add(fitness, "sleep", nap + 2400, value={**night, "bedtime": nap, "wake_up_time": nap + 2400, "has_stage": False, "has_rem": False, "items": [],
                                                     "sleep_deep_duration": 0, "sleep_light_duration": 0, "sleep_rem_duration": 0,
                                                     "sleep_awake_duration": 0, "awake_count": 0, "duration": 40})
        # Keys Freeband doesn't read.
        add(fitness, "vitality", index * DAY, value={"date_time": index * DAY, "latest_accumulated_vitality": 12})
        add(fitness, "single_spo2", midnight + 40_000, value={"time": midnight + 40_000, "spo2": 97})

    # Rows that can't be used.
    fitness.append(["steps", 12, '{"time":12,"steps":5,"distance":3,"calories":0}'])
    fitness.append(["sleep", first * DAY, '{"bedtime":17672'])
    fitness.append(["heart_rate", first * DAY, '{"time":0,"type":0}'])

    base = {"timezone": 22, "avg_hrm": 118, "max_hrm": 151, "min_hrm": 0, "calories": 210, "total_cal": 260, "train_effect": 2.3,
            "anaerobic_train_effect": 0, "vo2_max": 0, "recover_time": 14, "train_load": 61, "vitality": 9, "did": "made-up", "sport_type": 2}
    noon = first * DAY - 22 * 900 + 12 * 3600
    for n, (key, more) in enumerate([
        ("outdoor_walking", {"proto_type": 22, "duration": 1800, "distance": 2100, "steps": 2700, "avg_pace": 857, "max_pace": 640,
                             "min_pace": 1300, "avg_speed": 4.2, "max_speed": 5.63}),
        ("indoor_running", {"proto_type": 3, "duration": 1500, "distance": 3000, "corrected_distance": 3250, "steps": 3900}),
        ("indoor_riding", {"proto_type": 7, "duration": 2400, "distance": 0, "corrected_distance": 0, "vo2_max": 41}),
        ("spinning_bike", {"proto_type": 8, "duration": 1200}),
        ("free_training", {"proto_type": 8, "duration": 600, "anaerobic_train_effect": 1.5}),
        ("rowing_machine", {"proto_type": 13, "duration": 900}),
        ("something_new", {"proto_type": 8, "duration": 900}),
        ("outdoor_walking", {"proto_type": 22, "duration": 5000, "distance": 5200, "ends": -40}),  # ends before it starts
    ]):
        start = noon + n * DAY
        end = start + more.pop("ends", more["duration"] + 5)
        value = {**base, **more, "start_time": start, "end_time": end, "time": start}
        sport.append([key, start, "sport", json.dumps(value, separators=(",", ":"))])

    def write(path, header, rows, sort):
        with open(path, "w", encoding="utf-8", newline="") as f:
            out = csv.writer(f, lineterminator="\n")
            out.writerow(header)
            for row in sorted(rows, key=sort, reverse=True):
                out.writerow(row)

    account, sid = "1000000001", "made-up-device"
    for name in ("sample", "empty", "big", "other"):
        os.makedirs(os.path.join(folder, name), exist_ok=True)
    prefix = os.path.join(folder, "{}", f"20260113_{account}_MiFitness_")
    headers = {FITNESS: ["Uid", "Sid", "Key", "Time", "Value", "UpdateTime"], DAILY: ["Uid", "Sid", "Tag", "Key", "Time", "Value", "UpdateTime"],
               SPORT: ["Uid", "Sid", "Key", "Time", "Category", "Value", "UpdateTime"]}
    write(prefix.format("sample") + FITNESS, headers[FITNESS], [[account, sid, *r, r[1]] for r in fitness], lambda r: (r[2], r[3]))
    write(prefix.format("sample") + DAILY, headers[DAILY], [[account, sid, *r, r[2]] for r in daily], lambda r: (r[3], r[4]))
    write(prefix.format("sample") + SPORT, headers[SPORT], [[account, sid, *r, r[1]] for r in sport], lambda r: r[3])
    write(prefix.format("sample") + "user_member_profile.csv", ["Uid", "Name"], [[account, "Made Up, \"Test\""]], str)
    for name in headers:
        write(prefix.format("empty") + name, headers[name], [], str)
    write(prefix.format("other") + "shopping.csv", ["item", "price"], [["milk", 2]], str)

    # As many rows as a real copy of 21 months, to measure with.
    with open(prefix.format("big") + FITNESS, "w", encoding="utf-8", newline="") as f:
        f.write(",".join(headers[FITNESS]) + "\n")
        for n in range(616):
            midnight = (first - n) * DAY - 22 * 900
            for m in range(0, 1440, 4):
                f.write(f'{account},{sid},heart_rate,{midnight + m * 60},"{{""time"":{midnight + m * 60},""bpm"":{60 + m % 50},""type"":0}}",{midnight}\n')
            for m in range(0, 1440, 3):
                f.write(f'{account},{sid},calories,{midnight + m * 60},"{{""time"":{midnight + m * 60},""calories"":{1 + m % 9}}}",{midnight}\n')
            for m in range(600, 675):
                f.write(f'{account},{sid},steps,{midnight + m * 60},"{{""time"":{midnight + m * 60},""steps"":80,""distance"":55,""calories"":3}}",{midnight}\n')

    def pack(name, source, *options):
        path = os.path.abspath(os.path.join(folder, name))
        if os.path.exists(path):
            os.remove(path)
        subprocess.run(["zip", "-q", *options, path, *sorted(os.listdir(os.path.join(folder, source)))], cwd=os.path.join(folder, source), check=True)

    pack("locked.zip", "sample", "-P", PASSWORD)
    pack("locked-stored.zip", "sample", "-0", "-P", PASSWORD)
    pack("open.zip", "sample")
    pack("empty.zip", "empty", "-P", PASSWORD)
    pack("other.zip", "other")
    pack("big.zip", "big", "-P", PASSWORD)


# --- comparing ---------------------------------------------------------------------------------

def differences(a, b, at=""):
    if isinstance(a, dict) and isinstance(b, dict):
        for k in sorted(set(a) | set(b)):
            yield from differences(a.get(k), b.get(k), f"{at}.{k}")
    elif isinstance(a, list) and isinstance(b, list) and len(a) == len(b):
        for i, (x, y) in enumerate(zip(a, b)):
            yield from differences(x, y, f"{at}[{i}]")
    elif isinstance(a, float) or isinstance(b, float):
        if a is None or b is None or abs(a - b) > 1e-6:
            yield f"{at}: app {a}, expected {b}"
    elif a != b:
        yield f"{at}: app {str(a)[:80]}, expected {str(b)[:80]}"


def check(folder):
    app, failed = None, False
    for line in sys.stdin:
        if line.startswith("{"):
            app = json.loads(line)
        else:
            print(line, end="")
            failed |= line.startswith("FAIL")
    if app is None:
        sys.exit("FAIL the app's code printed no result")
    want = json.loads(json.dumps(read(os.path.join(folder, "sample"))))
    found = list(differences(app, want))
    for line in found[:20]:
        print("FAIL", line)
    minutes = sum(len(d["minutes"]) for d in want["days"].values())
    print(f"reference: {len(want['days'])} days, {minutes} minutes, {len(found)} differences")
    sys.exit(1 if found or failed else 0)


def report(folder):
    got = read(folder)
    days = got["days"].values()
    daily = collections.Counter()
    for row in table(folder, DAILY):
        if row["Tag"] == "daily_report" and row["Key"] == "sleep":
            v, day = json.loads(row["Value"]), got["days"].get(str(int(row["Time"]) // DAY))
            slept = sum((s["deep"] + s["light"] + (s["rem"] or 0)) if s["deep"] is not None else (s["wake"] - s["bed"]) // 60 for s in day["sleeps"]) if day else None
            daily["sleep days"] += 1
            daily["sleep days equal"] += slept == v["total_duration"]
    print("days", len(got["days"]), "with minutes", sum(bool(d["minutes"]) for d in days), "unreadable rows", got["bad"])
    print("daily report: steps shown on every reported day; minutes add up to it on", got["matching"], "of", got["reported"])
    print(dict(daily), "sleeps", sum(len(d["sleeps"]) for d in days), "naps", sum(s["nap"] for d in days for s in d["sleeps"]),
          "without stages", sum(s["deep"] is None for d in days for s in d["sleeps"]),
          "staged without REM", sum(s["deep"] is not None and s["rem"] is None for d in days for s in d["sleeps"]))
    print("resting heart rate on", sum(d["summary"]["resting"] is not None for d in days), "days, workouts", sum(len(d["workouts"]) for d in days))


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("make", "check", "report"):
        sys.exit(__doc__)
    {"make": make, "check": check, "report": report}[sys.argv[1]](sys.argv[2])
