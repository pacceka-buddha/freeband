# Export to Apple Health

What Freeband writes to Apple Health, when, and how it keeps every entry there once. `[CODE]` is this repository or Apple's documentation, `[MEASURED]` was seen in the iOS 27.3 simulator on 2026-12-25, with 620 made-up days in its real Apple Health store, `[UNVERIFIED]` is not checked yet. HRV has its own notes: `docs/HEALTH-HRV.md`.

The parts: `HealthExportSource` (one band's stored days as samples, and the ledger), `HealthExportMapping` and `HealthExportPlan` (no store, no HealthKit), `HealthExporter` (one run), `HealthExportService` (when, and what the screen shows), `HealthKitWriter` (the only file that calls HealthKit).

## 1. What is written

The source is the stored rows the screens show, not the band's raw files, so imported days need nothing special.

| Kind | Samples |
|---|---|
| Steps | One a minute. Where the day's total is higher than its minutes, the rest is one sample over the longest stretch without any record; without minutes, one sample for the day |
| Active calories | One a minute that has some, and nothing else: what the day's total has beyond its minutes is not written |
| Resting heart rate | The band's value, one sample over the day |
| Heart rate, blood oxygen | One reading a minute: from the minutes, else a reading started on the band, else the night's series. Live heart rates where the band has no record of the minute |
| Sleep | One sample a stage. A sleep without stages is one "asleep" sample without a stage |
| HRV | SDNN from the night's RR intervals (`docs/HEALTH-HRV.md`). Imported nights have none |

- Samples for a day end a second before it does, or when its total was read. Apple advises against samples of 24 hours or more ([saving data](https://developer.apple.com/documentation/healthkit/saving-data-to-healthkit)).
- Up to build 223 the active calories were one sample with the day's total, which Apple Health spreads evenly: a flat line all day. The next export removes or replaces those samples of Freeband's own and writes the minutes. Imported days are looked at again only while "Include imported days" is on.
- The minutes and the day's total don't always agree, and only the minutes are written: Apple Health spreads a sample over a stretch evenly, which draws a flat line nobody measured. So on a day with lost minutes (another app took the band's files) Apple Health shows fewer active calories than Freeband. `[MEASURED]` in one person's Mi Fitness history of 619 days (2026-12-29), the calories by the minute added up to the day's figure exactly on 588 days and within 2% on 618; 27 days had a few less and 4 had more. In Freeband's export from the same phone, every one of 629 days with a calorie total also had calories by the minute. More is written as measured, never scaled down.
- A day whose files have different UTC offsets (a flight) keeps its totals only: a stored day has one offset, so the times of its minutes are not certain. Apple Health then gets its steps and resting heart rate, and no active calories.
- Not written: scores, stress, the nightly RMSSD, distance, workouts.

## 2. Imported Mi Fitness days

A day that only came from an import (`docs/MIFITNESS-EXPORT.md`) is exported when "Include imported days" is on. It is off by default: Mi Fitness can write to Apple Health itself, and then its days are there already. A day with something from the band goes in as the app shows it, imported minutes included.

619 imported days are about 260,000 entries: 46,000 step minutes, 207,000 heart rates, about 3,000 sleep stages and a few daily values. So the work is cut up:

- Seven UTC days at a time, newest first, off the main thread. Saves are 500 entries at a time, removals 250.
- The ledger is one row per band and UTC day, 18 bytes an entry, with a stamp made from when that day's rows were last written. A run compares stamps and opens only the days that differ, so a run after a sync looks at a few days.
- Only while the app is in front, and never while a sync, an import, a restore or "parse again" is on. The screen stays awake while the Apple Health page is open.

## 3. Once, whatever happens

An entry's sync identifier is `freeband.v1.<random name of the band>.<kind>.<start, unix seconds>`. HealthKit replaces an entry when one with the same identifier and a higher version is saved ([sync identifier](https://developer.apple.com/documentation/healthkit/hkmetadatakeysyncidentifier), [version](https://developer.apple.com/documentation/healthkit/hkmetadatakeysyncversion)).

| What happens | What the export does |
|---|---|
| The run is cut short, or an answer gets lost | Every change is in the ledger before it is asked for. The next run asks again for those not confirmed, with the same identifier and version |
| A value changes | Same identifier, next version |
| A minute or a stage is gone | The entry is removed, but only on a day that still has its source |
| All files are parsed again | Same samples, nothing to send |
| Imported days are removed | Days left without any data are not touched: their entries stay. Imported again, they match the ledger |
| A file can't be read | The kinds it is about stay as they are on its day and the days next to it |
| A backup is restored | The backup carries the band's random name. Where the ledger is missing, the entries are written again under the same identifiers, with versions from the clock, so they replace the old ones |
| Data is deleted in Freeband | Entries stay. Nothing older is exported again, also when the band is removed and added again |
| A backup is restored over the same data | The ledger knows the entries: nothing is sent |
| Another Freeband, a second iPhone, or Mi Fitness writes the same band | **Everything is there twice.** Identifiers say nothing across apps, and an app can't remove another's entries. Only one app may write |

`[MEASURED]` HealthKit goes further than its documentation says: an entry with the same identifier and the *same* version replaces the old one too; one with a lower version is dropped without an error. After an entry is deleted, its identifier is accepted again with any version. Freeband doesn't depend on either.

"Remove Freeband's entries" takes out everything this copy wrote. "Check for duplicates" reads Freeband's own entries back and counts identifiers that are there more than once. Freeband asks for write access only; an app sees what it wrote itself without read access ([authorization](https://developer.apple.com/documentation/healthkit/authorizing-access-to-health-data); `[MEASURED]`).

Each run is kept with its time, days, entries written and removed, and how many were asked for again: on the Apple Health page (the latest ten) and as one line in the log. Counts and seconds only. Waiting is not counted.

`[MEASURED]` on a build machine, so an iPhone will differ:

| Run | Time |
|---|---|
| First export, 258,924 entries | 41 s |
| Repeat right after it, nothing to write | 0.1 s |
| App closed after more than 250 of 623 days, then opened: the rest, 154,138 entries, 2,925 of them asked for again | 25 s |
| Check for duplicates: 258,924 found, 258,924 expected, 0 twice | 4 s |
| Remove Freeband's entries: 0 left | 34 s |

The step total Apple Health gave for four of the days was the day's total in Freeband.

## 4. A copy signed without HealthKit

HealthKit needs the entitlement `com.apple.developer.healthkit`, and a signature can hold only what its provisioning profile has. Freeband reads the profile inside the app (`embedded.mobileprovision`); without the entitlement the Apple Health page says that this copy can't use it, and nothing else calls HealthKit. A copy from TestFlight has no such file; there the error iOS gives when asked for access (`Missing com.apple.developer.healthkit entitlement`, code 4) leads to the same text. `[MEASURED]`

To look before installing: Feather › Settings › Certificates › hold the certificate › Get Info › View Entitlements, and look for `com.apple.developer.healthkit`.

## 5. Next to the iPhone's own steps

The iPhone counts steps too. Nothing is built for that yet; this is what is known.

**What Apple says**

- `[CODE]` A statistics query merges the data of all sources unless it is asked for each source separately ([HKStatistics](https://developer.apple.com/documentation/healthkit/hkstatistics), [separateBySource](https://developer.apple.com/documentation/healthkit/hkstatisticsoptions/separatebysource)). The page doesn't say how.
- `[CODE]` The Health app has an order of sources for each kind of data, and the one at the top wins. A newly added app goes to the top, above the iPhone. The user changes the order, or turns a source off, under Steps › Data Sources & Access › Edit ([Apple Support](https://support.apple.com/en-us/108779)). So Freeband's steps come before the iPhone's until someone changes that.
- `[CODE]` A sample query returns every matching sample; its page says nothing about merging ([HKSampleQuery](https://developer.apple.com/documentation/healthkit/hksamplequery)).

**What Apple does not say**

- `[UNVERIFIED]` What happens when two sources cover the same time only in part, and whether statistics queries follow the order in the Health app. Two forum threads are about this, [772068](https://developer.apple.com/forums/thread/772068) and [842919](https://developer.apple.com/forums/thread/842919) (sleep). They were only seen in a search summary: the first is said to have Apple staff say that statistics queries remove duplicates, the second a developer who found that samples of the lower source are cut or split.
- `[UNVERIFIED]` What an app shows that adds up the samples itself. It would count both.

**What that means for the samples**

- Minutes are the safest shape: whatever the rule is, a minute can only stand against the same minute of the iPhone.
- The remainder sample of the steps (section 1) is the risky one. It can cover hours, and as the higher source it might push out all the iPhone counted in that time. A day without minutes is one such sample over the whole day.

**Where to change it.** `HealthExportMapping.steps` alone decides which step samples a day gets. It takes the day's minutes and total and returns samples, with no store and no HealthKit, and `ios/tests/health-export/main.swift` ("a day's steps") tests it. `HealthExportSource.samples` calls it once per day. Samples it no longer returns are removed from Apple Health when that day is looked at again; raise `HealthExportSource.version` so that every day is.

**How to measure it.** A simulator with two apps that write overlapping steps, and a statistics query over them, would answer both open points without a phone.

## 6. To check on an iPhone

`[MEASURED]` on an iPhone with a Smart Band 9 on 2026-12-25 (build 212, signed with Feather, a certificate that has HealthKit): the first export wrote 743 entries of 5 days in 0.3 s, a repeat right after it wrote none, and "Check for duplicates" found 743 of 743, none twice. The time asleep and the end of the night in the Health app were the ones in Freeband.

- [x] The time and the counts of a first export and of a repeat right after it.
- [x] A run cut short by closing the app, then finished: "Check for duplicates" finds none.
- [x] Active calories in Health hour by hour are Freeband's minutes, with no flat line.
- [ ] After reinstalling and restoring a backup: whether iOS still takes the old entries for this app's own.
- [ ] The Steps total in Health on a day with iPhone and band steps.
- [ ] A copy signed without the entitlement: it starts, syncs, and says so.

`[MEASURED]` on the same iPhone on 2026-12-29 (build 223):

- A repeat export wrote nothing. 1,943 entries found of 1,943, none twice.
- With imported days on, the app was closed after 336 of 639 days; the next launch wrote the rest and asked for 5,375 again. 268,361 found of 268,361, none twice. "Remove Freeband's entries" left 0, and the next export wrote the band's days again.
- Resting heart rate (3 days), the day's heart rate range (3 days) and the time asleep (1 night) were Freeband's. Blood oxygen and HRV samples were there.
- The active calories, one sample a day then, drew a flat line all day in the Fitness app's Move chart.

`[MEASURED]` on 2026-12-29 and 30 (build 236), active calories by the minute. The flat line is gone, and the user closed that bug on 2026-12-30.

- The first launch wrote 1,471 entries and removed the 6 day-long samples. 3,418 found of 3,418, none twice.
- A full day: 756 kcal in Health and in Freeband. A day another app had the band for hours: the hours with minutes matched, the others held only what the iPhone counted.
- Health keeps a source order for each kind of data. For active energy the iPhone was above Freeband, so one hour showed 13 of Freeband's 39 kcal until Freeband was moved to the top.
- The Fitness app's Move figure for the full day was 530, under Health's 756. `[UNVERIFIED]` how Fitness adds up sources on an iPhone without a Watch.
