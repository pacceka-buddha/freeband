"""Made-up Open-Meteo answers, and what Freeband should read from them (docs/WEATHER.md section 4).

    python3 check.py make FOLDER     writes the answers
    ./weather FOLDER | python3 check.py check
"""
import json, os, sys
from urllib.parse import parse_qsl, urlsplit

MIDNIGHT = 1798156800  # 2026-12-25 00:00 UTC, day 20812


def forecast(offset=0, start=MIDNIGHT - 86400):
    """Nine days from yesterday on, 24 hours; the sun stays down on the first two days."""
    days = [start - offset + n * 86400 for n in range(9)]
    return {
        "latitude": 64.139565, "longitude": -21.971603, "utc_offset_seconds": offset, "timezone": "Atlantic/Reykjavik", "elevation": 0.0,
        "current_units": {"time": "unixtime", "temperature_2m": "°C"},
        "current": {"time": MIDNIGHT + 39600, "interval": 900, "temperature_2m": -2.9, "relative_humidity_2m": 89, "weather_code": 53,
                    "wind_speed_10m": 11.3, "wind_direction_10m": 236, "uv_index": 0.35},
        "hourly": {"time": [MIDNIGHT + 39600 + n * 3600 for n in range(24)], "temperature_2m": [round(1.4 - n * 0.7, 1) for n in range(24)],
                   "weather_code": [[0, 3, 61, 86][n % 4] for n in range(24)], "wind_speed_10m": [n / 2 for n in range(24)],
                   "wind_direction_10m": [n * 15 for n in range(24)]},
        "daily": {"time": days, "weather_code": [55, 51, 85, 86, 85, 3, 45, 0, 99], "temperature_2m_max": [3.6 - n for n in range(9)],
                  "temperature_2m_min": [-6.5 - n for n in range(9)], "sunrise": [d if n < 2 else d + 40998 for n, d in enumerate(days)],
                  "sunset": [d if n < 2 else d + 55968 for n, d in enumerate(days)]},
    }


def changed(path, value, **more):
    answer = forecast(**more)
    at = answer
    for key in path[:-1]: at = at[key]
    if value is KeyError: del at[path[-1]]
    else: at[path[-1]] = value
    return answer


def air(offset=0):
    """Six days from yesterday on; the last one has too few hours to count."""
    start = MIDNIGHT - 86400 - offset
    times = [start + n * 3600 for n in range(192)]
    values = [20 + (n * 7) % 190 if n < 24 * 5 + 11 else None for n in range(192)]
    values[30] = None
    return {"utc_offset_seconds": offset, "current": {"time": MIDNIGHT + 39600, "us_aqi": 151.4},
            "hourly": {"time": times, "us_aqi": values}}


def expected_air(answer):
    """What the plain forecast has once this air quality is added to it."""
    forecast_answer = GOOD["plain"]
    hourly = dict(zip(answer["hourly"]["time"], answer["hourly"]["us_aqi"]))
    by_day = {}
    for t, value in hourly.items():
        if value is not None and 0 <= value <= 999: by_day.setdefault((t + answer["utc_offset_seconds"]) // 86400, []).append(round(value))
    report = expected(forecast_answer)
    now = answer["current"]["us_aqi"]
    hours = [round(hourly[row[0]]) if hourly.get(row[0]) is not None and 0 <= hourly[row[0]] <= 999 else None for row in report["hours"]]
    days = [max(by_day[day[0]]) if len(by_day.get(day[0], [])) >= 12 else None for day in report["days"]]
    return [None if now is None or not 0 <= now <= 999 else round(now), hours, days, True]


def air_changed(path, value):
    answer = air()
    at = answer
    for key in path[:-1]: at = at[key]
    at[path[-1]] = value
    return answer


AIR = {"air": air(), "air_no_now": air_changed(["current", "us_aqi"], None), "air_wild": air_changed(["current", "us_aqi"], 1e300),
       "air_wild_hour": air_changed(["hourly", "us_aqi", 36], -5)}
AIR_BAD = {"air_short": air_changed(["hourly", "us_aqi"], [1]), "air_error": {"error": True, "reason": "x"}}

PLACES = {"results": [
    {"id": 3413829, "name": "Reykjavík", "latitude": 64.13548, "longitude": -21.89541, "country": "Iceland", "admin1": "Capital Region", "population": 118918},
    {"id": 1, "name": "Singapore", "latitude": 1.28967, "longitude": 103.85007, "country": "Singapore"},
    {"id": 3413829, "name": "Reykjavík", "latitude": 64.13548, "longitude": -21.89541},
    {"id": 2, "name": "Nowhere", "latitude": -0.004, "longitude": 9.995001},
    {"id": 3, "name": "", "latitude": 1, "longitude": 1},
], "generationtime_ms": 0.6}

GOOD = {
    "plain": forecast(),
    # Auckland's clock is 13 hours ahead: its 25th starts at 11:00 UTC on the 24th
    "ahead": forecast(offset=46800),
    "behind": forecast(offset=-34200),
    "no_uv": changed(["current", "uv_index"], KeyError),
    "gap_in_hours": changed(["hourly", "temperature_2m", 5], None),
    "gap_in_days": changed(["daily", "temperature_2m_max", 7], None),
    "no_sun_times": changed(["daily", "sunrise"], [None] * 9),
}
BAD = {
    "error": {"error": True, "reason": "Latitude must be in range of -90 to 90°. Given: 95.0."},
    "empty": {}, "list": [],
    "no_current": changed(["current"], KeyError),
    "no_temperature": changed(["current", "temperature_2m"], None),
    "short_list": changed(["hourly", "weather_code"], [0]),
    "short_days": changed(["daily", "sunset"], []),
    "no_first_day": changed(["daily", "weather_code", 0], None),
    "unknown_code": changed(["current", "weather_code"], 42),
    "unknown_code_later": changed(["daily", "weather_code", 8], 100),
    "too_hot": changed(["hourly", "temperature_2m", 3], 99.0),
    "too_cold": changed(["daily", "temperature_2m_min", 3], -1e300),
    "humidity": changed(["current", "relative_humidity_2m"], 101),
    "wind": changed(["current", "wind_speed_10m"], -1),
    "direction": changed(["hourly", "wind_direction_10m", 2], 361),
    "text": changed(["current", "temperature_2m"], "2.9"),
}
CITIES = {"cities": PLACES, "cities_none": {"generationtime_ms": 0.4}, "cities_error": {"error": True, "reason": "x"}, "cities_broken": {"results": [{"id": 1}]}}
RAW = {"html": "<html><body>Sign in to the Wi-Fi</body></html>", "cut": json.dumps(forecast())[:900], "nothing": "", "cities_html": "<html>"}


def expected(answer):
    c, h, d, offset = answer["current"], answer["hourly"], answer["daily"], answer["utc_offset_seconds"]
    hours = [list(row) for row in zip(h["time"], h["temperature_2m"], h["weather_code"], h["wind_speed_10m"], h["wind_direction_10m"])]
    hours = hours[:next((n for n, row in enumerate(hours) if None in row), len(hours))]
    days = []
    for start, high, low, code, rise, down in zip(*(d[k] for k in ("time", "temperature_2m_max", "temperature_2m_min", "weather_code", "sunrise", "sunset"))):
        if None in (high, low, code): break
        sun = [rise, down] if rise is not None and rise != down else [None, None]
        days.append([(start + offset) // 86400, high, low, code] + sun)
    # Fetched on the 25th at 11:07:59 UTC: the 26th in Kiritimati (+14), the 25th in UTC, the 25th at 00:07 in Pago Pago (-11).
    sent = [[day[0] for day in days if day[0] >= today][:7] for today in (20813, 20812, 20812)]
    return {"now": [c["temperature_2m"], c["weather_code"], c["relative_humidity_2m"], c["wind_speed_10m"], c["wind_direction_10m"], c.get("uv_index", 0)],
            "hours": hours, "days": days, "sent": sent, "kept": True}


# Open-Meteo's table of codes (docs/WEATHER.md section 4), by the names Freeband gives the rows
SKY = {"clear": [0, 1], "partlyCloudy": [2], "overcast": [3], "fog": [45, 48], "lightRain": [51, 53, 55, 61], "rain": [63], "heavyRain": [65, 82],
       "freezingRain": [56, 57, 66, 67], "lightSnow": [71, 77], "snow": [73], "heavySnow": [75, 86], "showers": [80, 81], "snowShowers": [85],
       "thunderstorm": [95, 97], "hail": [96, 99]}


def asked(url):
    parts = urlsplit(url)
    # A query may only hold these characters as they are; everything else has to be escaped.
    assert all(ch.isascii() and (ch.isalnum() or ch in "-._~%&=,:@!$'()*;/?") for ch in parts.query), url
    return [f"{parts.scheme}://{parts.netloc}{parts.path}", dict(parse_qsl(parts.query, keep_blank_values=True)), parts.fragment]


def forecast_question(latitude, longitude):
    return ["https://api.open-meteo.com/v1/forecast", {
        "latitude": latitude, "longitude": longitude,
        "current": "temperature_2m,relative_humidity_2m,weather_code,wind_speed_10m,wind_direction_10m,uv_index",
        "hourly": "temperature_2m,weather_code,wind_speed_10m,wind_direction_10m",
        "daily": "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset", "past_days": "1", "forecast_days": "8", "forecast_hours": "24",
        "timezone": "auto", "timeformat": "unixtime", "wind_speed_unit": "ms"}, ""]


def search_question(name):
    return ["https://geocoding-api.open-meteo.com/v1/search", {"name": name, "count": "10", "language": "en", "format": "json"}, ""]


def make(folder):
    os.makedirs(folder, exist_ok=True)
    for name in os.listdir(folder):
        if name.endswith(".json"): os.remove(os.path.join(folder, name))
    for name, answer in (GOOD | BAD | CITIES | AIR | AIR_BAD).items():
        with open(os.path.join(folder, name + ".json"), "w", encoding="utf-8") as f: json.dump(answer, f, ensure_ascii=False)
    for name, text in RAW.items():
        with open(os.path.join(folder, name + ".json"), "w", encoding="utf-8") as f: f.write(text)


def check():
    got = json.load(sys.stdin)
    answers = got.pop("answers")
    want = {f"answer {name}": expected(answer) for name, answer in GOOD.items()}
    want |= {f"answer {name}": "unreadable" for name in list(BAD) + list(RAW) + ["cities_error", "cities_broken"]}
    want["answer cities"] = [[3413829, "Reykjavík", "Capital Region, Iceland", 64.14, -21.9], [1, "Singapore", "", 1.29, 103.85], [2, "Nowhere", "", 0, 10]]
    want["answer cities_none"] = []
    want |= {f"answer {name}": expected_air(answer) for name, answer in AIR.items()}
    want |= {f"answer {name}": "unreadable" for name in AIR_BAD}
    seen = {f"answer {name}": answer for name, answer in answers.items()}
    seen |= {"air url": asked(got["air_url"]), "forecast url": asked(got["forecast_url"]), "forecast url, zero": asked(got["forecast_url_zero"]),
             "search urls": [url if url == "nil" else asked(url) for url in got["search_urls"]],
             "sky": got["sky"], "due": got["due"], "request": got["request"], "good": got["good"]}
    want |= {
        "air url": ["https://air-quality-api.open-meteo.com/v1/air-quality", {
            "latitude": "64.14", "longitude": "-21.90", "current": "us_aqi", "hourly": "us_aqi", "past_days": "1",
            "forecast_days": "7", "timezone": "auto", "timeformat": "unixtime"}, ""],
        "forecast url": forecast_question("64.14", "-21.90"),
        "forecast url, zero": forecast_question("0.00", "0.01"),
        "search urls": [search_question(name) for name in ("Reykjavik", "São Paulo", "a&b=c+d#e/f?", "Ağrı")] + ["nil"] * 3,
        "sky": [next((name for name, codes in SKY.items() if code in codes), "nil") for code in range(-1, 101)],
        "due": [True, False, True, True, False, True, False, False, True, False],
        "request": [True, False, True, False],
        "good": [True, True, False, True, False, True, False, False],
    }
    # "-0.00" is the same place as "0.00"
    for name in ("forecast url", "forecast url, zero"):
        query = seen[name][1]
        for key in ("latitude", "longitude"):
            if query[key] == "-0.00": query[key] = "0.00"
    bad = sorted(name for name in want.keys() | seen.keys() if want.get(name) != seen.get(name))
    for name in sorted(want): print("FAIL" if name in bad else "OK  ", name)
    for name in bad: print(f"{name}\n  want {want.get(name)}\n  got  {seen.get(name)}")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    make(sys.argv[2]) if sys.argv[1] == "make" else check()
