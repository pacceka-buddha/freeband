# Small apps on the band, and the file upload behind them

Xiaomi's bands run small "quick apps" (Vela), shipped as `.rpk` files. Freeband lists the installed
ones, installs a file the user picks, opens an app and removes one. The page is there for every
band, and the band's own answers say what it can do. It has been tried on a Smart Band 9 only
(section 6).

Sources are marked as in the other notes:

- `[CODE]` read in a source: `GB/` is Gadgetbridge (`app/src/main/java/nodomain/freeyourgadget/gadgetbridge/`, commit 02d33e3), `GBP/` its protobuf files (`GBProtobufGenerator/src/main/proto/xiaomi/`), `ABC/` is AstroBox-NG-Module-Core (`src/`, commit 23573b9), `ABP/` AstroBox-NG-Module-Pb (`protos/xiaomi/`, commit 03a9201). Nothing is translated from them; the facts are written here and the Swift is written from this page.
- `[REPORT]` said in the fork's issue 33, not checked by Freeband.
- `[UNVERIFIED]` inferred, or Freeband's own choice.

## 1. The app messages (command type 20)

Every message is a `Command{type 20, subtype}` with its payload in field 22. [CODE] `GBP/wear_thirdparty_app.proto`, `ABP/wear_thirdparty_app.proto:7-55`, `ABP/wear.proto:73`

| subtype | from | field 22 holds | meaning |
|---|---|---|---|
| 0 | phone | nothing | list the installed apps |
| 0 | band | `1 { 1 [ app ] }` | the list; app = `{1 package (string), 2 fingerprint (bytes), 3 version code, 4 can be removed (bool), 5 name (string)}` |
| 1 | phone | `2 { 1 package, 2 version code, 3 file size }` | may this app be installed? |
| 1 | band | `3 { 1 status, 2 slice length }` | 0 = yes, send the file |
| 2 | band | `4 { 1 code, 2 package or 3 app }` | the result: 0 installed, 1 failed, 2 verification failed |
| 3 | phone | `5 { 1 package, 2 fingerprint }` | remove |
| 4 | phone | `6 { 1 { 1 package, 2 fingerprint }, 2 uri }` | open |
| 6 | band | `5 { 1 package, 2 fingerprint }` | see below |

[CODE] list: `GB/service/devices/xiaomi/services/XiaomiRpkService.java:203-205`, `:254-273`, `ABP/wear_thirdparty_app.proto:57-68`. Install: `XiaomiRpkService.java:233-252`, `:101-112`, `ABP/...:70-99`, `ABC/device/xiaomi/components/install.rs:640-665`. Remove: `XiaomiRpkService.java:207-231`. Open: `XiaomiRpkService.java:179-185`, `ABC/device/xiaomi/components/thirdparty_app.rs:185-200`.

- **The version code sent with 20/1.** Gadgetbridge sends the manifest's `versionCode` (`XiaomiRpkService.java:244-250`), AstroBox always sends 114514 (`install.rs:262`). Freeband sends the manifest's: it is the truth, and the band's answer says when it won't take it (status 5, downgrade).
- **Status values** of 20/1 and of the upload (section 2): 0 ready, 1 busy, 2 already there, 3 storage full, 4 battery low, 5 downgrade, 6 not supported, 7 too many, 8 network error, 255 failed. [CODE] `ABP/wear_common.proto:17-28`
- **The reply to 20/3 is not certain.** Gadgetbridge's own comments disagree ("Band may send a delete response in some cases", "Band sends no response to delete"), `XiaomiRpkService.java:96-100`, `:225-226`; AstroBox treats it as unanswered (`thirdparty_app.rs:47-52`). Freeband waits 3 seconds, then reads the list, and only the list says whether the app is gone.
- **The reply to 20/4 is not certain either.** AstroBox: no confirmed response (`thirdparty_app.rs:40-45`). Gadgetbridge waits for 20/6 before it sends the app messages (`XiaomiRpkService.java:155-167`); AstroBox reads 20/6 as the band app asking whether its phone app runs (`ABP/...:16`, `thirdparty_app.rs:67-83`), which only an app that talks to a phone would do. So Freeband says an app is open only after a 20/6 with its package, and otherwise that the band was asked to open it. It doesn't answer 20/6.
- **The uri of 20/4** is the package name, which Gadgetbridge says the official app sends (`XiaomiRpkService.java:139-140`). AstroBox sends a page address such as `hap://app/<package>/pages/index`.

## 2. The file upload (command type 22 and the data channel)

The same path carries watch faces (type 16) and apps (type 64); firmware is type 32, which Freeband
never sends. [CODE] `GB/service/devices/xiaomi/services/XiaomiDataUploadService.java:47-50`

1. The feature's own prepare command (20/1 for apps, 4/4 for watch faces) is accepted.
2. Phone: `Command{22,0}` with `24 { 1 { 1 type, 2 MD5 of the file (16 bytes), 3 file size } }`.
3. Band: `24 { 2 { 1 MD5, 2 status, 3 compression, 4 resume position, 5 slice length } }`. [CODE] `GBP/wear_mass.proto`, `ABP/wear_mass.proto:22-35`
4. The data, unencrypted, on the data channel (SPP v2 data packets, channel 2, opcode 1):

   ```
   envelope = 00 | type | MD5 (16) | size u32 LE | file | CRC32 of all before it, u32 LE
   part     = 02 01 | parts u16 LE | part number u16 LE (from 1) | slice of the envelope
   ```

   [CODE] `XiaomiDataUploadService.java:132-168`, `ABC/device/xiaomi/packet/mass.rs:82-110`
5. The band acknowledges each packet. The result arrives in the feature's own message (20/2, 4/5).

Rules:

- **Slice = the band's slice length minus 6.** AstroBox counts channel, opcode, parts and part number inside the length (`ABC/device/xiaomi/components/mass.rs:605-607`); Gadgetbridge takes off 4 (`XiaomiDataUploadService.java:154`). The smaller slice works for both.
- The slice length is the one in the 22/0 answer; without it, the one in the prepare reply; without both, 2048 (Gadgetbridge's default, `:83-87`). The three built-in Band 10 Pro faces keep their own fallback, 4096. Freeband accepts 32 to 64512, and no more than 65535 parts. [UNVERIFIED]
- **Resume.** A resume position other than 0 is the number of bytes of the *file* the band already has. [MEASURED: Smart Band 9, 3.1.35, 2026-12-31: 27 parts of 4090 bytes stopped, position 110408 = 27 × 4090 − 22] A restart of the band doesn't clear it. Then the envelope holds only the rest of the file, the MD5 stays the whole file's, the CRC32 covers this envelope, and the parts count from 1 again. [CODE] `mass.rs:89-110`, `XiaomiDataUploadService.java:132-153`. They disagree on the size field: AstroBox (`0c130ee`, `packet/mass.rs:89-103`) writes the size of the rest, Gadgetbridge (`:146`) the size of the whole file. Freeband does as AstroBox, and that works. [MEASURED: Smart Band 9, 3.1.35, build 283, 2026-12-31: 26 parts after byte 110408, then a success in 4/5 and the face in the list] Not tried with an app.
- Freeband stops when the position isn't inside the file. The built-in Band 10 Pro faces don't resume.
- Compression is never asked for.
- **V2 only.** Over V1 the parts would go through characteristic `0055` (`docs/BLE-V1.md`), which Freeband doesn't do. On such a band (a Band 8, a Watch S1 Active) the list, opening and removing can be asked for, and an install ends before the first command with a message that says why.
- At most 4 unacknowledged parts; after 6 seconds without an acknowledgement, or on a NACK, the waiting parts go again, three times at most. [UNVERIFIED]; the same as Freeband's watch faces (`docs/FREEBAND-TAP.md`).
- A `22` message with field `24.3 { 1 op, 2 type, 3 MD5 }` ends the upload when the MD5 is the file's (op: 1 pause, 2 cancel, 3 error). [CODE] `ABP/wear_mass.proto:37-48`
- A `status` (field 100) other than 0 on any reply is a refusal. [CODE] `GBProtobufGenerator/src/main/proto/xiaomi.proto:44`

## 3. The install conversation

`BandInstall` (`ios/Freeband/Band/BandInstall.swift`) runs it, for apps now and watch faces later:

1. **List.** Ask what is installed. No answer: stop, nothing is sent.
2. **Prepare.** Send the feature's prepare command.
3. **Upload** (section 2).
4. **Result.** Wait for the band's verdict. A success counts only after the last part went out; a failure at once.
5. **List again**, also when no verdict came.

Waits: 10 s for a list, 30 s for the prepare reply and the 22/0 answer (AstroBox's prepare timeout,
`ABC/device/xiaomi/config.rs:46`, `:69`), 120 s for the verdict (`:70`). [CODE] A 22 KB app took
25 seconds on a Band 9 with firmware 3.1.35. [REPORT]

What the page says:

| the band | the list afterwards | said |
|---|---|---|
| said installed | has the app | installed |
| said installed | doesn't have it | it said so, but doesn't list it |
| said installed | couldn't be read | it said so, the list couldn't be read |
| said failed | any | the install failed |
| said nothing | has the app, new or with another version | installed (by its list) |
| said nothing | otherwise | unknown: read the list again |
| refused to prepare | not read | why (full, battery, ...) |
| connection lost before the last part went out | not read | not installed |
| connection lost after it | not read | unknown: read the list again |

"Installed" is never said on the strength of the upload alone.

## 4. The `.rpk` file

A zip with a `manifest.json` at its root. Gadgetbridge reads `package`, `name`, `versionName` and
`versionCode` (1 when missing). [CODE] `GB/devices/xiaomi/XiaomiFWHelper.java:370-386`

Freeband refuses, before anything goes to the band: a file that isn't a zip; no `manifest.json`;
a manifest that isn't a JSON object, or has no usable `package` (letters, digits, `.`, `_`, `-`;
at most 128) or `name`; a `versionCode` that isn't a whole number from 0 to 4294967295; a file over
8 MB or a manifest over 256 KB (Freeband's own limits, for "small apps"). [UNVERIFIED] The signature
in the package is the band's to check (verdict 2).

## 5. What is reported elsewhere

- Installing from an iPhone works on a Band 9 with firmware 3.1.35. [REPORT]
- Firmware 2.3.98 is reported to hide added apps. [REPORT]
- A Band 10 Pro (M2552B1, 3.201.026) acknowledged 20/0 and 20/1 and answered neither. [MEASURED] `docs/FREEBAND-APP-CHECK.md`. So the page asks first and offers nothing else when there is no list.

## 6. To check on the device

Smart Band 9 (M2345B1, 3.1.35), with a small `.rpk` of the user's own. The `apps` and `install app`
lines of the log (Settings › Diagnostics) answer these:

1. Does 20/0 get an answer, and do its entries carry all five fields?
2. Which field does an empty list have, if the band has no added app?
3. 20/1: status and slice length. 22/0: status, resume position and slice length.
4. How long the upload takes, and whether any part has to be sent again.
5. Does 20/2 come, with which code, and does the list then show the app?
6. Installing the same file again, and an older version: which status?
7. 20/3: is there a reply, and is the app gone 3 seconds later?
8. 20/4: does the app open, and is there a 20/6?
9. A file that is not a signed app: what does the band answer?
10. Turning Bluetooth off during an upload, then reading the list: nothing half-installed?

`[MEASURED]` on that band on 2026-12-31 (build 267), with a free game of 111,502 bytes that was not on it before:

- 1: yes. Each entry has package, fingerprint (20 bytes), version, removable and name.
- 3: 20/1 is answered with field 22.3 {1 = 0} and no slice length. 22/0 gives status 0, resume position 0 and slice length 4096, so 28 parts of 4090 bytes.
- 4: 8 seconds from the first part to the verdict. Nothing was sent again.
- 5: 20/2 comes with code 0 and the app's entry, and the next list has the app.
- 8, in part: the band sends 20/6 with an app's package and fingerprint by itself. Opening an app from the phone was not tried.

- 7: the app is gone from the next list, tried twice. Whether 20/3 itself is answered was not looked at.
- 10, with a watch face and by closing Freeband: `docs/WATCH-FACES.md` section 5.

Still open: 2, 6 and 9.
