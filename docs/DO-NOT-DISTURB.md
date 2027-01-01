# Do Not Disturb: read and change the band's own setting

What Freeband sends to read and change the Do Not Disturb a band keeps, what it does with the answers, and what is still to be checked on a band.

Marks: `[CODE]` read in a source, `[REPORTED]` seen by someone else on a device, `[MEASURED]` seen on a device with Freeband, `[UNVERIFIED]` inferred or not tried yet.

**State on 2027-01-01: built from two sources' schemas. A Smart Band 9 doesn't answer it** (section 2.2); not tried on any other band. Which message carries the setting is inferred from names.

This is the band's own setting. It has nothing to do with the Focus or Do Not Disturb of the iPhone, and Freeband doesn't keep the two in step.

## 1. Sources

| Short name | What it is |
|---|---|
| `PB` | AstroBox-NG-Module-Pb at `03a9201`, `protos/xiaomi/`. Its schemas are derived from the nanopb schemas of Xiaomi's firmware (`clean_nanopb.py`), so names are likely right; it is a list of names, not code that talks to a band |
| `GB` | Gadgetbridge at `02d33e37`. `GB proto` is `GBProtobufGenerator/src/main/proto/xiaomi/wear_system.proto`; `GB service` is `app/src/main/java/nodomain/freeyourgadget/gadgetbridge/service/devices/xiaomi/services/XiaomiSystemService.java` |

AstroBox's Core (`23573b9`) and `band9-rust-ios` (`bffccde`) don't use Do Not Disturb. `GB` never sends it. Mi Fitness's own code for it has not been read.

## 2. Messages

The envelope is the usual `Command{type 1, subtype 2, payload, status 100}` (`docs/CAPABILITIES.md` 1.1). Do Not Disturb is type 2 (system), its payload is `system`, field 4, and in it `timing_setting`, field 11. [CODE] `PB wear.proto:57`, `wear_system.proto:144`

| Subtype | Name in `PB` | Phone sends | Band answers |
|---|---|---|---|
| 22 | `GET_QUIET_MODE` | nothing: `08 02 10 16` | [UNVERIFIED] 2/22 with `system.timing_setting` |
| 23 | `SET_QUIET_MODE` | `system.timing_setting` | [UNVERIFIED] perhaps 2/23 with a status |

[CODE] subtypes: `PB wear_system.proto:65-66`. That field 11 belongs to these two subtypes is [UNVERIFIED]: `PB` has one list of subtypes and one list of payloads, and doesn't say which goes with which.

The band also sends 2/23 without being asked: `GB` has a handler for it that only logs field 11, and never asks for it. [CODE] `GB service:91`, `:177-179`. Most likely this is how the band tells the phone that the setting was changed on the band. [UNVERIFIED]

### 2.1 Fields of `timing_setting`

[CODE] `PB wear_system.proto:289-295`, the mode's values `:23-29`, a time `wear_common.proto:558-563`.

| Field | Name in `PB` | Meaning | How sure |
|---|---|---|---|
| 1 | `timing_mode`, required | 0 on all day, 1 scheduled, 2 off, 3 smart | 0 and 2 are in both sources: `GB proto:205-207` calls field 11 `{status 1: 0 enabled, 2 disabled}` (`:28-29`). 1 and 3 are `PB` alone [UNVERIFIED] |
| 2 | `start_time` | `{hour 1, minute 2}`, both required; `PB` also has second 3 and millisecond 4 | [UNVERIFIED], `PB` alone |
| 3 | `end_time` | as field 2 | [UNVERIFIED], `PB` alone |
| 4 | `repeat_days` | a bit mask of days | [UNVERIFIED]. **No source says which bit is which day.** Alarms use Monday 1 to Sunday 64 (`docs/ALARMS.md`), but that is another message, so Freeband doesn't assume it |
| 5 | `timestamp` | not known | [UNVERIFIED] |

What smart does is not said anywhere.

A change that sets 22:00 to 07:00, as these schemas make it [UNVERIFIED]:

```
08 02 10 17 22 10 5a 0e 08 01 12 04 08 16 10 00 1a 04 08 07 10 00
```

Raise to wake (2/24 and 2/25, field 7) has the same first three fields (`PB wear_system.proto:297-309`), so `MiSchedule` can read it too. It is not built.

### 2.2 Smart Band 9: not shared

[MEASURED, `M2345B1`, 3.1.35, 2027-01-01]

- 2/22 gets no answer, while other questions in the same minutes do.
- Turning Do Not Disturb on and off on the band sent no 2/23.
- While that was done, the band sent type 23 subtype 2 four times: `08 17 10 02 ca 01 04 62 02 08 01`. It has nothing to do with this setting: the same message comes on connecting. In `PB` it is a request for the list of shared devices, audio only.
- On connecting, the band reports its system settings (2/42, `system_setting` 35) with `wear_setting` only, and no `dnd_mode`.

So no known message carries this band's setting.

## 3. What Freeband does

**No answer.** When 2/22 stays unanswered for 10 seconds, Freeband asks for the battery level (2/1), which every band answers, and waits up to 5 seconds. With an answer, the connection stays open and the page says that this band doesn't share the setting. Without one, the connection is dead and is closed. [MEASURED, same band and day] The band answered the battery question at once, and a sync on the same connection worked afterwards.

Every change is three steps in one session (`BandExchange`): ask 2/22, send 2/23, wait a second, ask 2/22 again.

**Reading.** The answer counts only when all of this is so, and otherwise nothing can be changed and the page says that this band's setting can't be read:

- it is 2/22 with one field 4, and in that exactly one field 11;
- field 1 is there once and is 0, 1, 2 or 3;
- fields 2 and 3 are each there at most once, and each that is there has one hour below 24 and one minute below 60;
- fields 4 and 5 are each there at most once, as numbers;
- with mode 1, fields 2 and 3 are both there.

Fields Freeband doesn't know are allowed and kept.

**Changing.** The 2/23 is the `timing_setting` the band just sent, byte for byte, with only what is new replaced:

- off, on and smart replace field 1. The times stay as the band had them.
- a schedule replaces field 1 with 1 and, where they differ, the hour and minute in fields 2 and 3. A band that sent no time gets `{hour, minute}` added.
- fields 4 and 5 and every unknown field go back as they came.

Nothing is sent when the fresh answer doesn't match what the page showed (mode and times), or when the change is already so.

**The band's reply to 2/23.** A status (field 100) other than 0 is a refusal. Status 0 is a yes. A 2/23 that carries `timing_setting` and no status is taken for the band's own news and left alone; a 2/23 with neither is "unclear". Silence for 5 seconds is no fault. Whatever the reply, the band is asked again, and only that answer counts: a wrong guess about the reply costs a few seconds, never a wrong screen.

**The log** has every message of the session whole, as hex: `→ do not disturb 2/22 …`, `← do not disturb 2/22 …`, and the same for 2/23. A 2/23 that isn't taken as the reply shows as `← do not disturb, not awaited: 2/23 …`.

## 4. The page

Band › Connection and data › Do Not Disturb. For every band: what the band answers decides.

- Off, On and Scheduled, with the band's own start and end. A schedule can run over midnight; a start equal to the end can't be saved.
- Smart is there only once the band has reported mode 3 while the page is open.
- Repeat days are not shown, since their bits are not known. When the band sends the field, the page says that Freeband leaves them as they are.
- The page shows only what the band reported, never what was asked for.

## 5. What is not built

- Following the iPhone's Focus. iOS only tells an app whether some Focus is on, and doesn't wake it when that changes (`docs/CAPABILITIES.md` 10.2).
- The "sync with phone" switch some bands have (2/15, `system_setting.dnd_mode`, `PB wear_system.proto:757-759`, `:805`).
- Keeping the page current while the band changes: the 2/23 the band sends by itself is not read outside this page's own session.

## 6. To check on the device

Reading first; it changes nothing.

Smart Band 9: no (section 2.2). On another band:

- [ ] Does the band answer 2/22 at all, and with `system.timing_setting`? Which of fields 1 to 5 are there, and any others?
- [ ] Does field 1 match what the band itself shows: off, on, scheduled?
- [ ] With a schedule set on the band: do fields 2 and 3 hold its start and end? What is in fields 4 and 5?
- [ ] What does the band reply to 2/23: a status, nothing, or the setting?
- [ ] Does the band really switch, and does the next 2/22 say so?
- [ ] Does a schedule over midnight turn on and off at the right times?
- [ ] If a change is answered but doesn't stay: is it field 5, which Freeband sends back unchanged?
- [ ] Which repeat bits are which day, if the band's own screen lets you choose days.
