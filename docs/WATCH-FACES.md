# Watch faces: list, switch, delete

What Freeband sends to read the watch faces installed on a band, show another one and delete one, and what it does with the answers. Installing a face from a file is not part of this (`docs/CAPABILITIES.md` 13.1 and 13.2 have the notes for it).

Marks: `[CODE]` read in a source, `[REPORTED]` measured by another project on its own device, `[MEASURED]` seen on a device with Freeband, `[UNVERIFIED]` inferred or not tried yet.

**State on 2026-12-25: nothing in this file has been tried on a band with Freeband's own page.** Section 5 is the list for the first run.

## 1. Sources

| Short name | What it is |
|---|---|
| `GB` | Gadgetbridge at `02d33e37`. `XiaomiWatchfaceService.java` is `app/src/main/java/nodomain/freeyourgadget/gadgetbridge/service/devices/xiaomi/services/XiaomiWatchfaceService.java`, `wear_watch_face.proto` is under `GBProtobufGenerator/src/main/proto/xiaomi/` |
| `PB` | AstroBox-NG-Module-Pb at `03a9201`, `protos/xiaomi/` |
| `CORE` | AstroBox-NG-Module-Core at `23573b9`, `src/device/xiaomi/` |
| `B9` | band9-rust-ios at `bffccde`. It has no license, so only facts were taken from it |

`B9` runs on a Smart Band 9 Ceramic (`miwear.watch.n66tc`) over the same BLE V2 channel as Freeband (`README.md:26`).

## 2. Messages

The envelope is the usual `Command{type 1, subtype 2, payload, status 100}` (`docs/CAPABILITIES.md` 1.1). Watch faces are type 4 and their payload is field 6. [CODE] `GB XiaomiWatchfaceService.java:44`, `PB wear_watch_face.proto:7-38`

| Subtype | Phone sends | Band answers |
|---|---|---|
| 0 list | nothing but type and subtype: `08 04 10 00` | `6{1{1[] face}}` |
| 1 show a face | `6{2: id}` | `6{4: success}` |
| 2 delete a face | `6{2: id}` | `6{4: success}` |

[CODE] `GB XiaomiWatchfaceService.java:46-48, 102-104, 154-161, 191-198`; `PB wear_watch_face.proto:9-12, 24-27`; `CORE components/watchface.rs:221-243`.

The two writes carry the id as a string, exactly as the list gave it. Example, showing the made-up face `123456789`: `08 04 10 01 32 0b 12 09 31 32 33 34 35 36 37 38 39`.

One face in the list:

| Field | Type | Meaning | Source |
|---|---|---|---|
| 1 | string | id, digits as text | both |
| 2 | string | name | both |
| 3 | bool | the band shows this face now | both |
| 4 | bool | can be deleted. Optional; Freeband takes a missing one as "no" | both |
| 5 | uint64 | version | `PB`; unknown in `GB` |
| 6 | bool | can be edited | `PB`; unknown in `GB` |
| 7, 8, 9 | string | background colour, background image, style | `PB` |
| 10 to 20 | | complications, image formats, trial flag | `PB` |

[CODE] `GB wear_watch_face.proto:19-31`, `PB wear_watch_face.proto:78-103`. Freeband reads 1 to 4 and logs which others came.

The answer to a write:

- `success 4` is a bool in `PB` (`:27`) and a number called `ack` in `GB` (`:11`). `CORE` takes true as done and false as refused (`components/watchface.rs:130-148`), `B9` takes only 1 as done (`crates/band9-core/src/session.rs:942-957`). Freeband: 1 is yes, 0 is no, anything else is unclear.
- `status 100` other than 0 is an error and replaces the payload. 1 not supported, 2 not ready, 3 failed, 4 wrong parameter, 5 to 7 busy, 255 unknown. [CODE] `PB wear.proto:77`, `wear_common.proto:5-15`
- A 4/1 that carries `id 2` and no `success 4` is not an answer: the band sends it on its own, most likely when a face is chosen on the band itself (`docs/SOURCES-2026-11-13.md`, "Type 4 subtype 1"). [UNVERIFIED] Freeband doesn't count it as the answer to a switch.

What is known from devices:

- [MEASURED] Smart Band 9 (`M2345B1`, 3.1.35), Freeband build 212, 2026-12-25: 4/0 lists 4 faces, all with fields 3, 4, 5, 6, 9, 11 and 18, two also with 13. A switch (4/1) was tried twice, to another face and back. Both times the answer came within a second and was `08 04 10 01 32 02 20 01`, so `success 4` is 1 and there is no status, and the list asked for one second later marked the new face. No other 4/1 came with it.
- [REPORTED] 4/0 works on a Band 9: 11 faces, one of them current (`B9 docs/PRODUCT-RESEARCH.md:44`). Its 4/1 is written and was never confirmed on a band (same line, and `README.md:83`). It has no delete.
- [MEASURED] 4/0 works on a Band 10 Pro (`M2552B1`, 3.201.026): 16 faces (`docs/FREEBAND-APP-CHECK.md`).
- [REPORTED] 4/0, 4/1 and 4/2 work on a Band 8 (`M2239B1`, 2.3.14) over BLE V1, where the answer to a switch sometimes doesn't come. From the text of upstream pull request 15.

## 3. Ask, change, ask again

`BandExchange` (`ios/Freeband/Band/BandExchange.swift`) runs this for any setting: it knows nothing about watch faces and does no Bluetooth.

1. Ask the question (here 4/0).
2. With no change wanted, that's all. Otherwise the feature looks at this fresh answer and gives the command to send, or none when the change no longer makes sense.
3. Send the change and wait for its answer: yes, no, unclear, or none within 10 seconds.
4. Wait one second, then ask the question again, whatever the answer was. The pause was a guess at how long the band needs before its list is up to date. [MEASURED] It is long enough on a Band 9.
5. What the screen shows is the second answer. "Yes" to the change alone is never shown as done.

Nothing is sent a second time. A command without an answer ends the wait; the user decides whether to try again. (The channel's own resending after a NACK stays: there the band says it did not get the frame.)

After any missing answer the session is closed instead of being handed to Stay connected, so a late answer can't be taken for the answer to a later question.

## 4. Rules

- The list is read when the page opens and is not stored.
- Before a write, the list is read again in the same session, and the rules are checked on that one: someone may have changed the face on the band since the page opened.
- Freeband refuses to delete the face the band shows now, a face without `can be deleted`, and a face that is no longer in the list. `GB` has the same rules (`:171-184`).
- Showing the face that is already shown sends nothing.
- A delete is confirmed by the user first, in a dialog that names the face.
- A list with a face without an id, or with the same id twice, is not shown: a write could then hit the wrong face.
- When the connection drops after a write went out, the page says that it doesn't know, marks the list as old and allows nothing but reading it again.
- The page is offered for the Smart Band 9 only (`Band.supportsWatchFaces`), the model it is meant to be tested on. Freeband Tap, Live and Scores on the Band 10 Pro don't use any of this.

## 5. To check on the device

Ticked: checked on a Smart Band 9 (firmware 3.1.35) with build 212 on 2026-12-25.

The log (Settings › Diagnostics › Share log) has every answer: the list as one line per face with all its fields, the answers to 4/1 and 4/2 whole as hex, and any list that isn't understood whole as hex. A face's id and name are the same on every band and say nothing about whose it is.

- [x] The list has the same faces as the band, and the right one is marked as shown.
- [ ] Which faces have `can be deleted`. All 4 in the list had it. Are the ones that came with the band without it, or not in the list?
- [x] What names look like, and whether any is empty: Chinese names for Xiaomi's faces, none empty.
- [x] The answer to 4/1: `success 4`, within a second.
- [x] The list is already right one second after a switch.
- [x] The band sends no 4/1 with an id after a switch from the phone.
- [ ] Whether it sends one when a face is chosen on the band (needs Stay connected).
- [ ] The answer to 4/2, and that the face is gone from the band's own list too.
- [ ] A switch with the band out of reach halfway ends as "don't know", not as done.

`[MEASURED]` again on 2026-12-29 (build 223): the page listed 4 faces; a face chosen on the band showed on the page; the first face was set again from the phone. With Bluetooth off the page says so, greys the list and claims no change, and it works again once Bluetooth is back. Turning Bluetooth off right after a tap did not catch a switch halfway: it had finished.

## 6. Tests

`ios/tests/protocol` covers the commands, the list, the answers, the rules and whole conversations with made-up faces: a switch and a delete that work, one the band refuses, one it doesn't answer, one it says yes to without doing it, a lost connection, and the cases where nothing may be sent. `check_vectors.py` builds the expected bytes itself.
