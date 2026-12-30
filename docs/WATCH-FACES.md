# Watch faces: list, switch, delete, install

What Freeband sends to read the watch faces installed on a band, show another one, delete one and install one from a file (section 7), and what it does with the answers.

Marks: `[CODE]` read in a source, `[REPORTED]` measured by another project on its own device, `[MEASURED]` seen on a device with Freeband, `[UNVERIFIED]` inferred or not tried yet.

**State:** listing and switching work on a Smart Band 9 (2026-12-25, 2026-12-29). Installing a face from a file (section 7) works there too (2026-12-31). So does deleting one. Section 5 is the list of what is checked and what is open.

## 1. Sources

| Short name | What it is |
|---|---|
| `GB` | Gadgetbridge at `02d33e37`. `XiaomiWatchfaceService.java` is `app/src/main/java/nodomain/freeyourgadget/gadgetbridge/service/devices/xiaomi/services/XiaomiWatchfaceService.java`, `wear_watch_face.proto` is under `GBProtobufGenerator/src/main/proto/xiaomi/` |
| `PB` | AstroBox-NG-Module-Pb at `03a9201`, `protos/xiaomi/` |
| `CORE` | AstroBox-NG-Module-Core at `23573b9`, `src/device/xiaomi/` |
| `B9` | band9-rust-ios at `bffccde`. It has no license, so only facts were taken from it |

In section 7, `GB` paths without a folder are under `app/src/main/java/nodomain/freeyourgadget/gadgetbridge/devices/xiaomi/`, and `CORE` paths under `src/device/xiaomi/`.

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
- The page is there for every band: the messages are the same, and a write is always checked against the list the band gives. Only a Smart Band 9 has been tried. Freeband Tap, Live and Scores on the Band 10 Pro don't use any of this.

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

For installing (section 7). Ticked: checked on a Smart Band 9 (firmware 3.1.35) with build 269 on 2026-12-31, with one free face made for the Band 9 (216,132 bytes):

- [x] The answer to 4/4 is the bare code in 6.5 (0), without an id or a part size. The answer to 22/0 names the part size, 4096, with status 0 and resume position 0.
- [x] It installs. The verdict comes in field 6.7 with the id, code 3 (in use), and two fields no source names: 3 = 1 and 4 = 2. The new list has the face.
- [x] The band shows the new face by itself: the list marks it as shown, and Freeband sent no 4/1.
- [x] The new face has `can be deleted`, and deleting it works once another face is shown: the next list is without it.
- [x] The preview picture in that file is 122 × 310, which passes the shape check (0.394 to 0.392).
- [x] The same file again, with the face still on the band: the band refuses it in its answer to 4/4 (the exact code was not noted), and Freeband says that it has the same or a newer version.
- [ ] A face made for another model that Freeband lets through (a Band 8 face has the same screen): what the band answers. Only with a face the user chose and accepts the risk for.
- [x] Stopped halfway, by closing Freeband during the upload (Bluetooth off was not tried): the band goes on working, its list has the old four faces, and an app installs normally. The same face can't be started over, because 22/0 then names a resume position. It was 110408 of 216132 bytes: 27 parts of 4090 bytes less the 22 bytes in front of the file, so it counts bytes of the file. Installing another file does not clear it. Neither does a restart of the band: an hour later 22/0 named the same position. So Freeband sends the rest itself (`docs/BAND-APPS.md` section 2): with build 283 the band took it, installed the face and showed it. After this last try the band showed a red "couldn't sync" (as its wearer remembers it). Every sync around it had worked, so the message is probably about the face the band had agreed to take. [UNVERIFIED]
- [x] A face for a Band 9 Pro is refused before anything is sent: its preview picture is 230 × 328.
- [x] 216 KB took 15 seconds, from the upload's answer to the verdict.

`[MEASURED]` again on 2026-12-29 (build 223): the page listed 4 faces; a face chosen on the band showed on the page; the first face was set again from the phone. With Bluetooth off the page says so, greys the list and claims no change, and it works again once Bluetooth is back. Turning Bluetooth off right after a tap did not catch a switch halfway: it had finished.

## 6. Tests

`ios/tests/protocol` covers the commands, the list, the answers, the rules and whole conversations with made-up faces: a switch and a delete that work, one the band refuses, one it doesn't answer, one it says yes to without doing it, a lost connection, and the cases where nothing may be sent. `check_vectors.py` builds the expected bytes itself.

## 7. Installing a face from a file

For every band that speaks BLE V2 (over V1 Freeband can't send files, `docs/BAND-APPS.md` section 2). Tried on a Smart Band 9 only. The user picks a `.bin` or `.mwz` file in Files. Freeband ships no third-party face and downloads none. No firmware is ever sent: the upload type is fixed to 16.

### 7.1 The conversation

The same as for an app (`docs/BAND-APPS.md` section 3, `BandInstall.swift`), with these messages. The upload itself is `docs/BAND-APPS.md` section 2, with type 16.

| Step | Message | Source |
|---|---|---|
| 1. list | 4/0 (section 2) | |
| 2. ask | 4/4, field 6.6 {1 id (string), 2 size in bytes, 3 version} | `PB wear_watch_face.proto:114-127`, `CORE components/install.rs:616-640`; `GB XiaomiWatchfaceService.java:201-215` sends id and size only |
| 3. answer | 4/4, field 6.9 {1 id, 2 code, 3 compression, 4 part size}, or the bare code in 6.5 | `PB wear_watch_face.proto:28, 32, 129-134`, `CORE components/install.rs:62-73` |
| 4. upload | 22/0, then the file in parts, type 16 | `CAPABILITIES.md` 13.1 |
| 5. verdict | 4/5, field 6.7 {1 id, 2 code} | `PB wear_watch_face.proto:136-149` |
| 6. list | 4/0 again | |

- The version is the file's own, bytes 4 to 7 (7.2). `CORE resutils.rs:215-240` says the band compares it with the version of an installed face of the same id and lets only a higher one replace it (read there from a band's firmware, not from a Band 9). [UNVERIFIED]
- Code in the answer to 4/4: 0 go on, 1 busy, 2 already there, 3 no room, 4 battery low, 5 older than what is installed, 6 not supported, 7 too many, 8 network, 255 failed. [CODE] `PB wear_common.proto:17-28`. 2 is also "already installed" in `GB wear_watch_face.proto:14`.
- Code in the verdict: 0 verification failed, 1 installation failed, 2 success, 3 in use. 2 and 3 are success. [CODE] `PB wear_watch_face.proto:138-143`, `CORE components/install.rs:536-545`
- `GB` waits for no verdict: it switches to the face when the upload ends (`XiaomiWatchfaceService.java:242-263`). Freeband doesn't: the end of the upload means nothing by itself, and it switches nothing.
- Freeband goes on only when the reply names this id and asks for no compression.

What the page says afterwards:

- "Installed" needs the verdict 2 or 3 and the face in the new list. A verdict without a readable list is said as such. Without a verdict (none in 120 seconds) the face must be in the new list and not in the old one.
- After anything but "installed", the list on the page is marked as old until it is read again.

### 7.2 The file

A `.bin` face. All numbers little-endian.

| Offset | Size | What | Source |
|---|---|---|---|
| 0 | 4 | `5A A5 34 12` | `CORE resutils.rs:212-213`; `GB XiaomiFWHelper.java:389` checks the first two |
| 4 | 4 | version | `CORE resutils.rs:214-240` |
| `0x20` | 4 | where the preview picture starts; 0 is none | `GB XiaomiFWHelper.java:350-367` |
| `0x28` | to a NUL | id: decimal digits | `GB XiaomiFWHelper.java:394-404` |
| `0x68` | to a NUL | name, or `FF FF FF FF` for a name per language | `GB XiaomiFWHelper.java:406-427` |
| `0x74`, `0x78` | 4, 4 | with `FF FF FF FF`: offset and size of the table of names | `GB XiaomiFWHelper.java:410-411` |

- The table of names: a u64 with one bit per language, then a u32 length for every set bit, lowest first, then the names in the same order. Bit 0 is `en_US`, bit 12 `tr_TR`. [CODE] `GB XiaomiFWHelper.java:57-89, 248-297`. Freeband takes the phone's language if it is one of these two and present, else English, else the first. The name is only for the screen.
- The preview picture's header: u8 pixel format, u8 compression, u16 unused, u16 width, u16 height, u32 length, then the pixels. [CODE] `GB XiaomiFWHelper.java:309-316, 430-435`
- `CORE` looks for the id as the longest run of letters and digits in the 24 bytes from 34 (`resutils.rs:83-95`, `config.rs:84-85`), which covers `0x28`. Freeband reads `0x28` as `GB` does.
- The three faces in `ios/Freeband/Resources` (made for the Band 10 Pro) match: `5A A5 34 12`, version 0, the id at `0x28`, the name at `0x68`, and a preview of 336 × 480, that band's screen. [CODE]
- Another format starts with `00 00 06 07 00 02 00 01` and has no id where the above has it (`GB XiaomiFWHelper.java:55, 442-461`). Freeband refuses it.

A `.mwz` package is a zip with the `.bin` the band gets inside it. Freeband takes the only `.bin` in the root, or the only one anywhere when the root has none, and refuses a package with several, or with an encrypted one. Nothing else in the package is read. [CODE] `CORE resutils.rs:185-210` (which takes the first of several)

### 7.3 Made for another model?

**Nothing in the file is known to name a model.** No source reads one, and none was found in Freeband's own three faces.

What the file does have is the preview picture's size. `GB` refuses a face whose preview doesn't have the shape of the band's screen: not larger than the screen, and width to height within 2 % of the screen's, unless it is a preview size it knows for that model. [CODE] `GB XiaomiInstallHandler.java:110-137, 159-167`

The screens, by the band's name. [CODE] `getScreenSize` in `GB watches/`:

| Band | Screen | Source |
|---|---|---|
| Band 8, Band 9 | 192 × 490 | `MiBand8Coordinator.java:61-62`, `MiBand9Coordinator.java:58-59` |
| Band 8 Active, Band 9 Active | 172 × 320 | `MiBand8ActiveCoordinator.java:57-58`, `MiBand9ActiveCoordinator.java:69-70` |
| Band 8 Pro, Band 9 Pro, Band 10 Pro | 336 × 480 | `MiBand8ProCoordinator.java:72-73`, `MiBand9ProCoordinator.java:71-72`, `MiBand10ProCoordinator.java:61-62` |
| Band 10 | 212 × 520 | `MiBand10Coordinator.java:86-87` |
| Redmi Watch 5 Active | 320 × 385 | `RedmiWatch5ActiveCoordinator.java:78-79` |
| Watch S1 Active | 466 × 466 | `XiaomiWatchS1ActiveCoordinator.java:67-68` |

The preview sizes `GB` knows (122 × 310, 230 × 328 and 180 × 216) all pass the shape check on their own bands. Freeband does the same and no more:

| Preview | Freeband |
|---|---|
| wider or taller than the screen, or another shape | refuses the file; nothing is sent |
| the screen's shape | sends it after a confirmation that says the file names no model |
| none | sends it after a confirmation that says Freeband can't tell the screen |
| any, on a band that isn't in the table | sends it after a confirmation that says Freeband doesn't know this band's screen |

On a Band 9 this refuses faces for the Pro bands, the Active ones and the Band 10 (4 % off). **It can't tell faces apart for bands with the same screen**, such as a Band 8 and a Band 9. For those, and for a file without a preview, only the band's own refusal is left, and how it refuses a foreign face is not known. [UNVERIFIED]

### 7.4 Limits and screen

- Files over 16 MB are not read. The limit is Freeband's own.
- The screen stays awake during an install, and the page asks to keep Freeband open and the band close.
- When the band holds part of the file from an earlier try, only the rest is sent (`docs/BAND-APPS.md` section 2).

