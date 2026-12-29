# Weather: current conditions and forecast on the band

What Freeband sends so the band's own weather screen has something to show, where the forecast comes from, and when it is refreshed.

Marks: `[CODE]` read in a source, `[REPORTED]` seen by someone else on a device, `[MEASURED]` seen on a device with Freeband, `[UNVERIFIED]` inferred or not tried yet.

**State on 2026-12-25: works on a Smart Band 9** (`M2345B1`, firmware 3.1.35, build 212): the band shows the weather of the picked city. The details in section 7 are not compared one by one yet.

## 1. Sources

| Short name | What it is |
|---|---|
| `GB` | Gadgetbridge at `02d33e37`. `XiaomiWeatherService.java` is under `app/src/main/java/nodomain/freeyourgadget/gadgetbridge/service/devices/xiaomi/services/`, `XiaomiWeatherConditions.java` under `.../gadgetbridge/devices/xiaomi/`, `wear_weather.proto` under `GBProtobufGenerator/src/main/proto/xiaomi/`. A bare `:123` below is a line of `XiaomiWeatherService.java` |
| `PB` | AstroBox-NG-Module-Pb at `03a9201`, `protos/xiaomi/` |
| `GB#1234` | an issue or pull request of Gadgetbridge on Codeberg |
| `MI` | Xiaomi's support pages, `mi.com/.../support/faq/details/KA-…` |
| `OM` | Open-Meteo's pages and answers, read on 2026-12-25; the air quality pages on 2026-12-29 |
| `EPA` | airnow.gov/aqi/aqi-basics, read on 2026-12-29 |

AstroBox's Core and `band9-rust-ios` don't use weather. The Mi Fitness notes (`docs/MIFITNESS-2026-11-13.md`) only name type 10; its weather code has not been read.

## 2. Messages

The envelope is the usual `Command{type 1, subtype 2, payload, status 100}` (`docs/CAPABILITIES.md` 1.1). Weather is type 10 and its payload is field 12.

| Subtype | Direction | Payload in field 12 | Source |
|---|---|---|---|
| 0 current conditions | phone → band | `1 current` | `GB :69, 304-328`, `PB wear_weather.proto:10, 24` |
| 1 daily forecast | phone → band | `2 forecast` | `GB :70, 330-387` |
| 2 hourly forecast | phone → band | `2 forecast` | `GB :71, 389-418` |
| 3 the band asks for an update | band → phone | `5 place`, may be missing | `GB :72, 522-562`, `PB :13` |
| 4 air pressure | phone → band | `3` float | `PB :14, 26`; not in `GB` |
| 5 which places do you have | phone → band, answered | nothing; the answer has `4 places` or status 1 | `GB :73, 584-600` |
| 6 the list of places, in order | phone → band | `4 places` | `GB :74, 471-480` |
| 7 add a place | phone → band | `5 place` | `GB :75, 289-298` |
| 8 remove places | phone → band | `4 places` | `GB :76, 627-633` |
| 9 read the settings | phone → band | nothing | `GB :77`, `PB :19`; `GB` never sends it |
| 10 write the settings | phone → band | `6 settings` | `GB :78, 498-520` |

[CODE] for the whole table.

### 2.1 Fields

[CODE] `GB wear_weather.proto:6-97`, `PB wear_weather.proto:33-104`.

- **Place**: `code 1` string, `name 2` string. Places: `1[]`.
- **Metadata** (field 1 of current and forecast): `time 1` string, `city 2` string, `place 3` string, `place code 4` string, `is the current location 5` bool.
  - `GB` sends an empty `city` and puts the name in `place` (`:264-265`).
  - The time is ISO 8601 with a colon in the offset, `2026-12-25T14:07:59+04:00`, in the phone's time zone (`:263, 680-686`). UTC is `+00:00` there, not `Z`. Freeband writes it the same way.
  - The code is `accu:` and a number. `GB` makes the number up from the name (`:278-280`), so the band doesn't check it.
- **Value with a unit**: `unit 1` string, `value 2` **sint32** (zigzag). `PB` calls it int32 (`wear_common.proto:565-568`). sint32 is right: [MEASURED] a Band 10 Pro (`M2552B1`, 3.201.026) showed 17 °C, 43 %, 32 °C and 68 % for values written as sint32 (`docs/FREEBAND-LIVE.md`); read as int32 they would have been doubled. Values below zero have not been seen on a band by us.
- **Range**: `from 1`, `to 2`, both sint32 in both sources.

**Current** (`GB :310-324`): `metadata 1`, `condition 2` (section 2.2), `temperature 3` `{"℃", whole °C}`, `humidity 4` `{"%", n}`, `wind 5` `{direction in degrees as text, Beaufort number}`, `UV 6` `{"", n}`, `air quality 7` `{text, n}`, `warnings 8` (empty), `pressure 9` float, optional.

**Forecast**: `metadata 1`, `entries 2 {1[]}`. An entry:

| Field | Daily (`GB :337-372`) | Hourly (`GB :394-403`) |
|---|---|---|
| 1 air quality | `{text, n}` | `{text, n}` |
| 2 condition, range | code, code | 0, code |
| 3 temperature, range | **highest, lowest** | 0, temperature |
| 4 temperature unit | `"℃"` | `"℃"` |
| 5 sun | `{sunrise 1, sunset 2}`, same format as the time, empty when there is none | not sent |
| 6 wind | not sent | `{direction, Beaufort}` |

- The highest comes first although the field is called `from`: Mi Fitness sends it that way, and the other way round a Watch S4 showed them swapped. [REPORTED] `GB#6135`
- Entries have no date or hour of their own. The first day is today (`GB :334-336`); the first hour is the current one. [UNVERIFIED] that the band counts from the time in the metadata.
- **At most 7 days, today included.** A Band 8 silently ignores the whole forecast when there are more. [REPORTED] `GB#3663`, `GB :332`
- At most 23 hours (`GB :391`). A Band 8 answers the hourly forecast with status 1, not supported. [REPORTED] `GB#3663`
- Temperatures are always sent in °C. The band converts them when its setting says °F. [CODE] `GB :314, 498-520`

**Settings**: `temperature 1` (1 °C, 2 °F), `warnings 2` (0 not supported, 1 on, 2 off). `GB` sends only the first.

### 2.2 Condition codes

0 to 33. A code above that crashes a Watch S1 Active while it is on screen. [REPORTED] `GB XiaomiWeatherConditions.java:25-26`

0 clear, 1 cloudy (sun and clouds), 2 overcast, 3 shower, 4 thunderstorm, 5 hail, 6 sleet, 7 light rain, 8 moderate rain, 9 heavy rain, 10 to 12 rainstorms, 13 snow shower, 14 light snow, 15 moderate snow, 16 heavy snow, 17 blizzard, 18 fog, 19 freezing rain, 20 sandstorm, 21 to 25 rain between two of these, 26 to 28 the same for snow, 29 dust, 30 windy, 31 strong sandstorm, 32 dense fog, 33 snow. [CODE] `GB XiaomiWeatherConditions.java:27-60`

That 1 is the sun behind clouds and 2 is only clouds was seen on a Watch S4. [REPORTED] `GB#6141`

### 2.3 The place comes first

- [MEASURED] A Band 10 Pro didn't show current conditions for a place it didn't have (build 123), and showed them at once for the first one in its list (build 124). `docs/FREEBAND-LIVE.md`
- `GB` asks for the list (10/5), adds its place when it isn't there (10/7), sends the order (10/6), then the weather. When 10/5 is answered with status 1 the band keeps no list: `GB` adds the place and sends the weather. [CODE] `GB :424-488, 584-595`
- **A place must not be added twice.** On a Band 8 that made two entries with the same code and the weather app crashed. [REPORTED] `GB#3663`
- 10/7 answered with status 3 may mean the place was there already. [CODE] `GB :191-193`
- `GB` removes every place it has no weather for (`:643-665`). Freeband doesn't: see section 3.

### 2.4 Answers

- 10/1, 10/2, 10/6, 10/7, 10/8 and 10/10 are answered with a status: 0 done, 1 not supported, others in `docs/WATCH-FACES.md` section 2. [CODE] `GB :107-241`
- Nothing is known about an answer to 10/0. `GB` has no case for it, and on the Band 10 Pro none was seen in the first try (`docs/FREEBAND-LIVE.md`). Freeband doesn't take a missing one as a failure.
- [MEASURED] A Band 9 answers 10/6, 10/7 and 10/10 with status 0, and 10/0, 10/1 and 10/2 not at all within 4 seconds. The weather is on the band all the same, so those three missing answers mean nothing there.

### 2.5 Known about the Smart Band 9

- [REPORTED] Weather from Gadgetbridge 0.83.1 "looks correct" on a Smart Band 9, with these messages. The air quality `GB` sends when it has none, `{"Unknown", 0}`, is visible as "AQI 0 Unknown" on the widget and in the detail view. `GB#4653`
- [REPORTED] Its weather app shows the update time, an icon, the current temperature, the day's temperatures, air quality, the place, sunrise and sunset. `MI KA-230336`
- [REPORTED] A Band 9 **Pro** clears its weather at midnight and waits for new data. Mi Fitness sends seven days, every 30 minutes. `MI KA-515586`. [UNVERIFIED] whether the Band 9 does the same.
- [REPORTED] A band never fetches weather itself. `MI KA-170930`

- [MEASURED] It had 9 places from before, answered 10/5 with all of them, and took a tenth. With that one put first (10/6) it shows its weather.
- [MEASURED] It asks for weather by itself (10/3): several times in a row after connecting, and twice in the ten minutes after the first weather. One of the two updates that followed got no answer to anything (`weather: unconfirmed`), at a time when another app seemed to use the same connection; the next one went through.

## 3. What Freeband sends

`MiWeather` builds the messages and `WeatherPush` is the conversation (`ios/Freeband/Band/MiWeather.swift`, no Bluetooth in it):

1. Ask for the places (10/5). No answer in 5 s, or an error other than 1: stop, nothing is sent.
2. Remove the city Freeband put there before, if the user has picked another one since (10/8). Add the city if it isn't in the list (10/7). Places Freeband didn't add are left alone.
3. If something changed, ask for the places again. If the city still isn't there, stop: the band wouldn't show its weather.
4. If the city isn't the first in the list, send the list with it in front (10/6). [MEASURED] The Band 9 shows the first one.
5. Send the unit (10/10), the current conditions, 7 days and 23 hours, one after the other, and wait up to 4 s for the answers.

With status 1 to 10/5, steps 2 to 4 are only "add the city".

- The city's code is `accu:` and its number at GeoNames, so the same city always has the same code.
- `is the current location` is false: the user picked the city.
- Air quality is the US index with the name of its category (section 4.1). Where there is none, it is sent as `{"Unknown", 0}`, the form that is known to work on a Band 9. `PB` marks the field as required, so leaving it out could make the band drop the message. [UNVERIFIED]
- Pressure is left out: it is optional, and the Band 9's weather app doesn't list it.

## 4. Where the weather comes from

Open-Meteo, which needs no account and no key. [CODE] `OM /en/terms`, `/en/licence`, `/en/docs`, `/en/docs/geocoding-api`

- **Terms:** free for non-commercial use, for example "private or non-profit websites or apps that do not have subscriptions or advertising", with fewer than 10,000 requests a day. Freeband has neither. Each phone asks for itself, a few dozen times a day at most.
- **Credit:** the data is under CC BY 4.0. A link to Open-Meteo has to be shown where the data is shown, with the licence and a note that it was changed. The city search is based on GeoNames, also CC BY 4.0. The Weather page has both.
- **What they keep:** the server's log has the IP address and may have the coordinates; it is deleted after 90 days.
- **What is sent:** the text typed in the city search, and the picked city's coordinates rounded to two decimals (about a kilometre). Nothing about the user or the band: city names are always asked for in English, and the headers iOS fills with the phone's languages and versions are replaced by fixed ones. No cookies and no cache are kept.

One request brings everything: `GET https://api.open-meteo.com/v1/forecast` with `current`, `hourly` (24 hours from the current one), `daily` (yesterday to a week ahead), `timezone=auto`, `timeformat=unixtime` and `wind_speed_unit=ms`. Seen in real answers on 2026-12-25:

- Times are true Unix times. A day starts at the city's midnight, so its date is `time + utc_offset_seconds`.
- Where the sun doesn't rise, sunrise and sunset are both the start of the day. Freeband sends empty texts then.
- An error is HTTP 400 with `{"error": true, "reason": …}`. A city search without a match is HTTP 200 without `results`.

The band's list of days starts with the phone's date, not the city's, since the band goes by its own clock. That is why yesterday is asked for: the city may be a day ahead or behind.

Open-Meteo's weather codes (WMO), and what the band gets. [UNVERIFIED] on a band:

| Open-Meteo | Band |
|---|---|
| 0 clear, 1 mainly clear | 0 |
| 2 partly cloudy | 1 |
| 3 overcast | 2 |
| 45, 48 fog | 18 |
| 51, 53, 55 drizzle, 61 slight rain | 7 |
| 63 rain | 8 |
| 65 heavy rain, 82 violent showers | 9 |
| 56, 57, 66, 67 freezing | 19 |
| 71 slight snow, 77 snow grains | 14 |
| 73 snow | 15 |
| 75 heavy snow, 86 heavy snow showers | 16 |
| 80, 81 rain showers | 3 |
| 85 snow showers | 13 |
| 95, 97 thunderstorm | 4 |
| 96, 99 thunderstorm with hail | 5 |

A code that isn't in Open-Meteo's table makes the answer unreadable rather than a wrong picture.

### 4.1 Air quality

A second service of Open-Meteo, also without account or key. [CODE] `OM /en/docs/air-quality-api`, `/en/terms`, `/en/licence`

`GET https://air-quality-api.open-meteo.com/v1/air-quality` with the same rounded coordinates, `current=us_aqi`, `hourly=us_aqi`, `past_days=1`, `forecast_days=7`, `timezone=auto` and `timeformat=unixtime`.

- **Data:** Copernicus Atmosphere Monitoring Service (CAMS), the European forecast (11 km) and the global one (45 km). The page asks for credit to the CAMS ENSEMBLE data provider and to Open-Meteo; the Weather page has both.
- **No daily value.** There are only hours. Freeband gives a day the highest of its hours in the city, and only when at least 12 of them have a value.
- **The forecast is shorter than the weather's.** Asked for seven days, an answer for Berlin on 2026-12-29 had values up to five days ahead and nothing after. Those days get "Unknown".
- Hours start at the same moments as the forecast's, also in a zone with half an hour (seen for UTC+5:30).

**The scale** is the US index, 0 to 500. It is the one with the familiar range: the European one is 0 to 100 and more, and a band reading it as the usual index would make bad air look good. [UNVERIFIED] what scale the band's own colours assume. The names are the EPA's categories: [CODE] `EPA`

| Index | Sent as |
|---|---|
| 0–50 | Good |
| 51–100 | Moderate |
| 101–150 | Unhealthy for some (the EPA's "Unhealthy for Sensitive Groups", shortened for the screen) |
| 151–200 | Unhealthy |
| 201–300 | Very unhealthy |
| 301 and more | Hazardous |

Weather never waits for it to work: when the air quality can't be had, the forecast goes out with "Unknown", and the log says `weather: no air quality`.

## 5. When it is refreshed

Freeband doesn't wake the phone for weather. It uses the moments when it is awake and the band is there:

- **After a sync**, whoever started it: the user, opening the app, iOS's background refresh, or the band through Stay connected (`docs/STAY-CONNECTED.md` 4.1). Only if the last weather is more than 50 minutes old, is from another date, or never reached this band. Syncs in the background come at most once an hour.
- **When the held session opens or the band reports a change** (Stay connected), under the same rule.
- **When the band asks** (10/3), which only arrives with Stay connected. The answer is the forecast from the last 30 minutes, or a new one. Requests within a minute of the last weather are left alone.
- **At once** when the user picks a city, changes the unit, turns weather on or taps "Send now".

After a failure Freeband tries again after the next sync, or at the next of the other moments that is at least 15 minutes later.

When it can't:

- Stay connected off and the app closed: only iOS's background refresh is left. iOS decides when, and may not do it for hours. Never after the app was swiped away.
- No internet, or the band out of reach: the band keeps what it has. A forecast from the last 3 hours of the same day is sent if a new one can't be had; an older one isn't.
- If the Band 9 clears its weather at midnight like the 9 Pro, its screen stays empty until the first chance after that.

A sync always goes first. The forecast is fetched before the band is contacted, and weather waits until no session runs. With Stay connected it goes through the open session; otherwise it opens a short one of its own, which doesn't show in the app's status. If the user or iOS starts anything else meanwhile, the weather session gives way at once and is tried again afterwards. The outcome of a sync never depends on it.

## 6. The log

Everything of type 10 can carry the place, so the log has only the subtype, the size and the status of these messages, never their content (`BandLogText`, tested). The lines Freeband adds say how many places the band has and which position the city is at, not their names. An error from the network is logged as its number, since its text has the address with the coordinates.

```
weather: after sync
weather: forecast received
→ weather 10/5, 4 bytes
← 10/5, 71 bytes, status 0
weather: 2 place(s) on the band, the city is not one of them
→ weather 10/7, 38 bytes
…
weather: answers: 10/10 0, 10/0 none, 10/1 0, 10/2 0
weather: sent
```

## 7. To check on the device

Ticked: checked with build 212 on 2026-12-25.

Smart Band 9, weather app and a watch face with weather, against the Weather page:

- [x] `weather: sent` in the log, and the status of each of the four messages: section 2.4.
- [x] The band shows the picked city's weather.
- [ ] The same current temperature as the Weather page.
- [ ] The next days: today first, highest and lowest the right way round, 7 days.
- [ ] Hours: whether there are any, and whether the first is the current one.
- [ ] A city below zero: the minus sign is there. Pick one that is cold on that day.
- [ ] A city with another time zone: the update time, and sunrise and sunset. Freeband sends the phone's time for them, as `GB` does.
- [x] °F: the band changes, also after going back to °C.
- [x] With other places still on the band, the picked city comes first.
- [x] A second city: the first one Freeband added is gone from the band.
- [ ] After midnight without a sync: whether the band still shows weather.
- [ ] Stay connected: whether opening the weather app on the band makes a 10/3 line in the log.
- [x] Air quality is on the band.
- [ ] The category's name, the air quality of the coming days, and whether a long name fits.

`[MEASURED]` on 2026-12-29 (build 223): °F reached the band and so did going back to °C; a second city replaced the first one Freeband had added; shortly after midnight the band's days began with the new day (syncs had happened since, so the box above stays open). A city below zero was sent and shown on the page; the minus sign on the band was not looked at.

`[MEASURED]` on 2026-12-29 (build 236): the air quality index on the page (London) was the service's, and the user saw it on the band, with the day's lowest and highest. Right after the update from a build without air quality none was sent: a forecast under 30 minutes old is sent again as it is, and this one was fetched by the old build. Picking another city fetched a new one.

## 8. Not done

- "Use my location" instead of a city. It needs the location permission, which the city list makes unnecessary.
- Warnings, more than one city.
- Other models. The messages are the same in `GB`, but `Band.supportsWeather` is true only for the Smart Band 9, the model this will be tested on.

## 9. Tests

`ios/tests/protocol` covers every message (below zero, UTC, no sunrise), the list of places, whole conversations with made-up cities, and the log filter; `check_vectors.py` builds the expected bytes itself. `ios/tests/weather` covers the addresses that are asked, reading good and bad answers, and the rules for when to send; its `check.py` works the values out again.
