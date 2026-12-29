# Alarms: list, add, change, turn on and off, delete

What Freeband sends to read and change the alarms a band keeps, what it does with the answers, and what is still to be checked on a Smart Band 9.

Marks: `[CODE]` read in a source, `[REPORTED]` seen by someone else on a device, `[MEASURED]` seen on a device with Freeband, `[UNVERIFIED]` inferred or not tried yet.

**State on 2026-12-25: list, add, on and off, and delete work on a Smart Band 9** (`M2345B1`, firmware 3.1.35, build 212), and the one alarm that was set vibrated. That was a single alarm, once, without smart wake. Repeats, chosen days and smart wake are not tried yet: section 6.

## 1. Sources

| Short name | What it is |
|---|---|
| `GB` | Gadgetbridge at `02d33e37`. A bare `:123` is a line of `app/src/main/java/nodomain/freeyourgadget/gadgetbridge/service/devices/xiaomi/services/XiaomiScheduleService.java`; `wear_clock.proto` is under `GBProtobufGenerator/src/main/proto/xiaomi/` |
| `PB` | AstroBox-NG-Module-Pb at `03a9201`, `protos/xiaomi/` |
| `GB#1234` | an issue or pull request of Gadgetbridge on Codeberg, read on 2026-12-25 |
| `MI` | Xiaomi's support page "How to use the Alarm function on the Xiaomi Smart Band 9?" (`mi.com/.../faq/details/KA-230319`). The page refuses automated reading; what is here is what a web search quoted from it |

AstroBox's Core (`23573b9`) and `band9-rust-ios` (`bffccde`) don't use alarms. Mi Fitness's own alarm code has not been read: it is not in the notes of 2026-11-13, and the app was not at hand.

## 2. Messages

The envelope is the usual `Command{type 1, subtype 2, payload, status 100}` (`docs/CAPABILITIES.md` 1.1). Alarms are type 17 and their payload is field 19. [CODE] `PB wear.proto:70, 77`

| Subtype | Phone sends in field 19 | Band answers | Used by Freeband |
|---|---|---|---|
| 0 list | nothing: `08 11 10 00` | 17/0 with `1 list` | yes |
| 1 add | `2 details` | 17/1 with `4 id` | yes |
| 2 change | `3 alarm` (id and details) | 17/2 on a Band 9; 17/5 in some sources, see 2.2 | yes, also for on and off |
| 3 delete one | most likely `4 id` | not known | no |
| 4 delete several | `5 {1[] id}` | 17/4 | yes, with one id |
| 5 on or off | `3 alarm`, whole | most likely 17/5 | no |

[CODE] subtypes: `PB wear_clock.proto:22-28`, `GB :70-73`. Payload fields: `PB wear_clock.proto:47-56`, `GB wear_clock.proto:7-18`. What is sent: `GB :440-536`, `:539`.

- 17/3 is only a name in `PB` (`REMOVE_CLOCK`); no source shows its payload. 17/4 does the same and is in use.
- 17/5: a capture of Mi Fitness with a Band 10 (`M2459B1`) shows it turning an alarm off, with the whole alarm in field 3. Turning on that way was not captured (`GB#6910`). [REPORTED] Gadgetbridge uses 17/2 for on and off on every band (`GB :508-512`), and so does Freeband: 17/2 has to work anyway, and it is one message less to find out about.

### 2.1 Fields

**List** (field 1 of the payload):

| Field | Meaning | Source |
|---|---|---|
| 1, repeated | one alarm | both |
| 2 | how many alarms the band has room for | `GB wear_clock.proto:42` ("10"), `PB :81` |
| 3, 4 | not known. 0 and 1 in `GB`'s notes, 1 and 1 on a Band 10 | `GB wear_clock.proto:43-44`, `GB#6596` |

**Alarm**: `id 1`, `details 2`; both are required in `PB` (`:84-85`).

**Details**:

| Field | Meaning | Source |
|---|---|---|
| 2 | time: `{hour 1, minute 2}`, more fields possible | both |
| 3 | repeat mode | both |
| 4 | days, only with mode 5 | both |
| 5 | on | both |
| 6 | label, a string. Required in `PB`; `GB` doesn't know it and never sends it | `PB wear_clock.proto:76` |
| 7 | 1 smart wake, 2 normal | `GB wear_clock.proto:58`, `:89-90`; not in `PB` |

- **Repeat mode**: 0 once, 1 every day, 2 working days, 3 holidays, 4 Monday to Friday, 5 chosen days, 6 every week, 7 every month, 8 every year, 15 none. [CODE] `PB wear_common.proto:511-522`. `GB` uses 0, 1 and 5 for alarms (`:83-85`, `:476-487`).
- **Days**: Monday 1, Tuesday 2, Wednesday 4, up to Sunday 64. [CODE] `GB wear_clock.proto:56` ("31 during week, 1 monday, 2 tuesday, 3 mon tue"); `GB` hands on its own flags unchanged (`:485`), where Monday is 1 and Sunday 64 (`model/Alarm.java:33-39`).
- **Id**: the band gives it out, also for an added alarm.
  - `GB` takes ids to start at 1 (`wear_clock.proto:49`, `:554`).
  - [REPORTED] On a Band 10 (firmware 3.2.7) they start at 0, and a new alarm got the free number 1 between 0 and 2 (`GB#6596`, `GB#6597`).
  - [MEASURED] On a Band 9 they start at 0 too: with one alarm, id 0, on the band, a new one got 1. After that one was deleted the other was still 0.
  - Freeband uses the ids exactly as the list gave them and expects nothing of them, 0 included.

[REPORTED] A list from that Band 10, times left out by its author: `08 11 10 00 9A 01 2E 0A 2C  0A 10 08 02 12 0C …  0A 12 08 00 12 0E …  10 0A 18 01 20 01`. Two alarms, ids 2 and 0, room for 10. The details are 12 and 14 bytes long: the time and three more small fields, and a fourth one in the second. That fits time, mode, on and smart, plus the days, with no label. [UNVERIFIED]

### 2.2 What the band answers to a change

- **Add**: 17/1 with the new id in field 4. [REPORTED] Band 10: `08 11 10 01 9A 01 02 20 01`, id 1 (`GB#6597`). [MEASURED] The same bytes from a Band 9, also for id 1. `GB` waits for 17/1 as well (`:119-128`).
- **Change**: the sources don't agree.
  - `GB`'s notes say an edit "returns 17, 5" (`wear_clock.proto:12`), and two pull requests wait for 17/5 (`GB#6410`, `GB#6597`).
  - A third waits for 17/2 (`GB#6910`); its answers are made up in its tests.
  - `GB` itself waits for nothing: a 17/2 or 17/5 ends in "Unknown schedule command" (`:153`).
  - [MEASURED] A Band 9 answers 17/2, also for on and off: `08 11 10 02 9a 01 02 20 01`, with 1 in field 4. The alarm's id was 1, so this doesn't tell whether field 4 is the id.
  - Freeband takes either one.
- **Delete**: 17/4 in `GB#6410` and `GB#6910`; nobody shows the bytes there. [MEASURED] A Band 9 answers with 17/4 and an empty payload: `08 11 10 04 9a 01 00`.
- **Refused**: `status 100` other than 0 (`docs/WATCH-FACES.md` section 2 has the codes), or field 8 of the payload: 1 over the limit, 2 invalid id, 3 invalid data, 4 holidays not supported. [CODE] `PB wear_clock.proto:7-12, 55`

A 17/2 or 17/5 that names another id is not the answer to the change. No source shows the band telling the phone on its own that an alarm changed; on a Band 10 nothing came after a delete on the band (`GB#6597`). So the list has to be read again.

### 2.3 What is known about the Smart Band 9

Three people, no logs, `GB#4608` and `GB#4653`:

- 2025-02-24: "entirely broken". The app showed about ten alarms, all 6:30; every change in the app added a 6:30 alarm to the band, turned off; alarms made on the band never came over.
- 2025-03-15: the alarms on the band and in Gadgetbridge don't match and don't affect each other.
- 2025-03-22: no problems with alarms on a Band 9, same Gadgetbridge version or older.

The issue is still open. 6:30 is what Gadgetbridge stores for an unused alarm (`GB#6410`), so its add did reach that band, and wrote defaults over what the user wanted. `GB#6410` names a cause: the app sends its stored alarms before it has read the band's. `GB#6597` names another: the band's ids are taken for the app's positions. Freeband stores no alarms, uses the band's ids, and writes nothing before it has read the list, so neither can happen. [MEASURED] With Freeband none of that happened on a Band 9: the alarm added was the alarm the band listed, and the one already there stayed as it was.

[MEASURED] More from that run:

- The list has room for 10, and 1 in both fields 3 and 4. There was no label in any alarm, and an alarm without one is taken.
- An alarm that was on the band before had 0 in field 7, where Freeband writes 1 or 2. Freeband shows anything but 1 as smart wake off.
- A "once" alarm stays in the list after it rang, turned off. Two minutes after its time it was still on, twelve minutes after it was off; when in between, and whether a snooze (10 minutes) has to do with it, was not seen.
- About a minute after the alarm's time the band didn't answer 17/0 within 10 seconds; 13 seconds later, in a new session, it did. [UNVERIFIED] whether it doesn't answer while it rings, or another app on the same connection was the reason.

### 2.4 Smart wake

`MI`, for the Band 9: in the 10 minutes before the alarm the band looks for light sleep and wakes you then; when it finds none, it wakes you at the set time. [REPORTED] So a smart alarm can come up to 10 minutes early. That field 7 is this setting is from `GB` only.

The same page says that alarms can be set on the band and in the app, and that snooze is 10 minutes.

## 3. Ask, change, ask again

`BandExchange` runs it (`docs/WATCH-FACES.md` section 3). New for alarms: a feature can name other subtypes the answer to its change may come with (`otherReplies`); alarms name 17/5 for a change. It counts only while that answer is awaited. Watch faces name none, so nothing changes for them.

1. Ask for the list.
2. Compare it with the one on the page, check the rules of section 4, and build the command from the list just read.
3. Send it once and wait for the answer, 10 seconds at most.
4. One second later ask for the list again, whatever the answer was.
5. Show that list. The page compares it with what it should be: the alarms from step 1 with this one change. The ids don't count in that, only times, days, on and smart: nothing says the band keeps its numbering after a delete.

What a change sends:

- **Add**: time, mode, days (mode 5 only), on, smart 1 or 2: the fields `GB` sends, in its order. No label.
- **Change**: the alarm as the band sent it in step 1, with only the changed values replaced. A label, seconds in the time and fields nobody knows go back as they came. When the repeat changes to once or every day, the days field is dropped, as `GB` never sends it then.
- **Delete**: 17/4 with this one id.

Examples, with made-up alarms:

- add 07:30, Monday and Tuesday, on, normal: `08 11 10 01 9a 01 10 12 0e 12 04 08 07 10 1e 18 05 20 03 28 01 38 02`
- delete id 0: `08 11 10 04 9a 01 04 2a 02 08 00`

## 4. Rules

- The list is read when the page opens, on pull to refresh and with every change. It is not stored.
- **The list has to be understood whole**, or nothing can be changed. Not understood: no list in the answer; an alarm without an id, or the same id twice; no time, mode or on; an hour over 23 or a minute over 59; a field of these twice. The page then says so, and the log has the answer as hex.
- A repeat mode Freeband can't set (2, 3, 6 and up), or chosen days without days, is shown as "a repeat set on the band". The other values can still be changed; the repeat goes back as it came. Mode 4 is shown as Monday to Friday, and mode 5 with all seven days as every day.
- **When the list differs from the one on the page, nothing is sent**: the page shows the new list and says so.
- Freeband doesn't add an alarm when the band is full, or when it didn't say how much room it has.
- Deleting asks first and names the alarm.
- "Done" is said only when the second list is exactly what it should be. If an alarm is missing or one is there that shouldn't be, the page names it.
- When the list couldn't be read after a change, the page says that it doesn't know, marks the list as old and allows nothing but reading it again.
- The page is offered for the Smart Band 9 only (`Band.supportsAlarms`).

## 5. What the log has

Settings › Diagnostics › Share log, lines with `alarms`:

- `→ alarms 17/…` every command, whole as hex;
- `← alarms: 2 alarm(s), room for 10 3=1 4=1`, then a line per alarm: `id 0 07:30 mode 5 days 3 on 1 smart 2`, with fields Freeband doesn't use after it. A label shows as its length;
- `← alarms 17/1 …` the answer to a change, whole as hex;
- `← alarms, not awaited: 17/…` anything else of type 17 that came during the conversation, whole as hex.

The hex of a list or a command has the alarm times in it, and a label if there is one. Read it, don't paste it.

## 6. To check on the device

Reading first; nothing is written before the first two are right. Ticked: checked with build 212 on 2026-12-25.

- [ ] With at least two alarms made on the band (one with chosen days, one off): the page has the same ones, with the same days.
- [ ] A change made on the band shows up after a pull to refresh.
- [x] The ids: from 0, and an alarm made later gets the next number.
- [x] Fields 3 and 4 of the list are both 1, no label (6) comes, smart (7) comes for every alarm.
- [x] How much room the band reports (field 2): 10.
- [ ] What the list looks like with no alarm at all.
- [x] Add: it is on the band, it vibrates, and the answer is 17/1 with an id.
- [x] An alarm is taken without a label.
- [x] Change: the answer is 17/2.
- [ ] Whether field 4 of that answer is the id: change an alarm with another id than 1.
- [x] On and off through 17/2.
- [x] Delete: the answer is an empty 17/4, and the other alarm keeps its id.
- [x] The list is already right one second after a change.
- [x] What becomes of a "once" alarm after it rang: off.
- [ ] Every day and chosen days: does it ring on the right days?
- [ ] Smart wake: does the band show it as on for that alarm? Whether it wakes early takes a few nights to tell.
- [ ] Whether the band takes 12-hour times from Freeband right: add one in the evening.

`[MEASURED]` again on 2026-12-29 (build 223): an alarm added for Monday, Wednesday and Friday with smart wake, then changed to every day without it, was seen on the band; with no day picked, Save is off; an alarm deleted on the page was gone from the band; an alarm made on the band (once, with smart wake) was on the page. Not looked at: whether the repeats and smart wake work when an alarm rings.

`[MEASURED]` reported by the user on 2026-12-30: alarms ring. Which repeat they had and whether smart wake woke early were not said, so those two boxes stay open.

## 7. Tests

`ios/tests/protocol` covers the commands, the list, the answers, the rules and whole conversations with made-up alarms: midnight and 00:xx, every weekday flag, once, every day and chosen days, smart on and off, unknown fields kept in a change, an alarm changed on the band meanwhile, a full band, a refused change, one without an answer, one the band says yes to without doing it or does differently, and a lost connection. `check_vectors.py` builds the expected bytes itself.
