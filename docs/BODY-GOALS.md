# Body details, daily goals and the goal alert

What Freeband sends so a band knows its wearer's body and daily goals, how it reads and changes the two goal settings a band can report, and what is still to be checked on a band.

Marks: `[CODE]` read in a source, `[MEASURED]` seen on a device with Freeband, `[UNVERIFIED]` inferred or not tried yet.

**State on 2027-01-01: tried on a Smart Band 9 (`M2345B1`, 3.1.35).** It answers both goal settings. It doesn't answer `8/0`, though its screen showed the step goal that was sent (section 2.3). What is open: section 6.

## 1. Sources

| Short name | What it is |
|---|---|
| `GB` | Gadgetbridge at `02d33e3`. A bare `:123` is a line of `app/src/main/java/nodomain/freeyourgadget/gadgetbridge/service/devices/xiaomi/services/XiaomiHealthService.java`; `wear_fitness.proto` is under `GBProtobufGenerator/src/main/proto/xiaomi/` |
| `PB` | AstroBox-NG-Module-Pb at `03a9201`, `protos/xiaomi/wear_fitness.proto` |

The envelope is the usual `Command{type 1, subtype 2, payload, status 100}` (`docs/CAPABILITIES.md` 1.1). Everything here is type 8 (health), payload `health(10)`.

| Subtype | What | `health` field |
|---|---|---|
| 0 | set the body details and the four goals | `userInfo 1` |
| 21 / 22 | read / write the goal alert | `goalNotification 13` |
| 42 / 43 | read / write which goal is the third one | `goalsConfig 38` |

[CODE] `GB :106-107`, `:113-114`, `:198`; `GB wear_fitness.proto:8, 21, 37`; `PB :23, 63-64, 71-72, 117-149`.

## 2. Body details and daily goals: `8/0`

`health(10).userInfo(1)` [CODE] `GB wear_fitness.proto:53-63`, `PB :185-205`, `GB :355-398`:

| Field | Meaning | Wire |
|---|---|---|
| 1 | height, cm | varint |
| 2 | weight, kg | float (wire type 5) |
| 3 | birth date as the number YYYYMMDD | varint |
| 4 | sex: 1 male, 2 female | varint |
| 5 | maximum heart rate | varint |
| 6 | calorie goal | varint |
| 7 | step goal | varint |
| 9 | standing goal, hours | varint |
| 11 | moving goal, minutes (`PB`: `goal_intensity`) | varint |

- `PB` also names 8 `maximal_met`, 10 `goal_sleep`, 12-15 `default_*`, 16-23 (name, blood type, emergency contact, illnesses), and marks 16 and 21-23 as `required`. Gadgetbridge sends none of them to Xiaomi bands (`GB :374-385`), and Freeband sends none either.
- **The whole message, every time.** No source reads these values from a band, so Freeband keeps its own copy and can't change one value alone. A message with a part missing might clear that part. [UNVERIFIED] `PB :24` names `REQUEST_USER_PROFILE = 7` without saying who asks whom; no source sends or handles it.
- `GB` sends `8/0` at every connection (`:280`), with 175 cm, 70 kg, a birth date of 2000-01-01 and default goals for what its user never entered. **Freeband doesn't:** it sends only when the user taps **Send to band**, and only when all values are entered. It never sends at connection, after a sync, after an update of the app or in the background.
- **Answer:** a command 8/0. `GB` reads only its status and takes it for an acknowledgement (`:198-200`). Freeband says "accepted" only for status 0, "refused" for any other status, and says that the band didn't say when there is no status. Silence and a lost connection have their own messages. Nothing is sent twice. After 10 seconds of silence Freeband asks for the battery level, which every band answers (section 2.3).

### 2.1 What goes into the message

- Height, weight and sex are the ones on the Profile page (`Profile.swift`); the band page edits the same values.
- **Birth date.** The profile had a birth year only. The band page adds month and day; the profile keeps the whole date as `birthDate` (YYYYMMDD), next to the `age` the scores use. Profiles and backups without it still load. Changing the birth year on the Profile page drops the month and day, which belonged to the old date; on the band page they stay in view and apply to the new year. Nothing is assumed: without all three, nothing is sent.
- **Sex** "Not set" means nothing is sent.
- **Maximum heart rate:** the one set on the Profile page; else 208 − 0.7 × age, rounded, with the age on the day of sending. The Profile page offers this as "From age", and the band page shows the number.
- The four goals are new values. They start as "Not set": Freeband proposes none.
- The goals and the birth date are part of the profile, so Freeband's own backup file carries them.

### 2.2 The log

`8/0` holds body values, so the log says only `8/0, N bytes` and the status, never the bytes (`BandLogText`). The `Body and goals` page logs no value either.

### 2.3 A band that doesn't answer

- [MEASURED, Smart Band 9 `M2345B1`, 3.1.35, 2027-01-01] One `8/0` of 36 bytes went out. No answer came in 10 seconds. Afterwards the band's own screen showed the step goal that had been sent.
- That the band took it from this message is [UNVERIFIED]: the goal from before the send was not read off the band. The last known one, set with Mi Fitness 13 days earlier, was another number.
- Freeband used to treat this silence as a dead connection, closed it and showed an error on the Band page. Now it asks for the battery level (2/1) and waits up to 5 seconds. With an answer the connection stays open, and the page says that the message was sent and that this band doesn't confirm it. Without one it is a dead connection, as before.

## 3. Goal alert: `8/21`, `8/22`

The band vibrates or shows something when a goal is reached. [UNVERIFIED]

- `health(10).goalNotification(13)`: 1 `enabled`, 2 a second number. [CODE] `GB wear_fitness.proto:127-130`, `GB :400-431`
- `PB` reads the same field as `VitalityReminder{1 reach_goal, 2 reach_help}` under the names `GET/SET_VITALITY_REMINDER` (`PB :71-72, 128, 747-750`). So field 2 may be a switch of its own. `GB` always writes 1 into it (`:417`); **Freeband writes it back as the band sent it** and changes field 1 only.
- Read, then write the band's own bytes with field 1 changed, then read again. The second read decides.
- No row when the band doesn't answer, refuses, or sends a field 1 that is not exactly one 0 or 1.

## 4. The third goal: `8/42`, `8/43`

Steps and calories are two of the band's goals; the third is standing hours or moving minutes.

- `health(10).goalsConfig(38)`: repeated 1 `currentGoals{1 id}`, repeated 2 `supportedGoals{1 id}`. [CODE] `GB wear_fitness.proto:181-192`, `GB :433-495`
- Ids: 1 step, 2 calorie, 3 intensity (moving), 4 stand. [CODE] `PB :348-361`, `GB :181-182`
- [MEASURED, Band 10 Pro `M2552B1`, 3.201.026, 2026-11-13] `8/42` answered `{current: [2, 1, 3], supported: [1, 2, 3, 4]}` (`docs/CAPABILITIES.md` 9.7).
- Freeband shows the choice only when the band supports both 3 and 4 and currently has exactly one of them. It writes the band's own list with that one entry's id changed, in the same place, then reads again. `GB` rebuilds the list and puts the third goal at the end (`:466-480`).

## 5. In the app

**Band › Body and goals**, on every band. Opening it reads `8/42` and then `8/21`, each in its own session; a row appears only if the band answered. The values are kept on the phone as they are chosen. **Send to band** sends `8/0`; before the first send to a band, a question says that it replaces what Mi Fitness set.

Reading height, weight and birth date from Apple Health, which issue 66 names as optional, is not built: it would need a new read permission.

## 6. To check on a band

Smart Band 9 `M2345B1`, 3.1.35 first.

1. ~~`8/42` and `8/21`: does the band answer, with what?~~ [MEASURED, 2027-01-01] Both answer.
2. ~~`8/0`: does the band answer, and with status 0?~~ [MEASURED, 2027-01-01] No answer at all (section 2.3).
3. Send a step goal the band doesn't show yet: does its screen change to it? Do the goals on the band's screen match the four sent? (Also a goal above what Mi Fitness offers.)
4. Calories, distance and heart-rate zones: do they change after other body values? Does the band keep the values after a restart?
5. Fields Freeband doesn't send: does the sleep goal (10) or anything else set with Mi Fitness stay?
6. Goal alert off and on: `status 0`, only field 1 changed on the next read, and does the alert stop and come?
7. Field 2 of the goal alert: what does the band send, and does it mean a second reminder?
8. Third goal: after changing it, does the band's third ring change?
9. The V1 bands (Band 8, Watch S1 Active): any answer at all.
