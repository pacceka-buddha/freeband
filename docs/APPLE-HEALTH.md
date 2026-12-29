# Export to Apple Health

What Freeband writes to Apple Health, when, and how it keeps every entry there once. `[CODE]` is this repository or Apple's documentation, `[MEASURED]` was seen in the iOS simulator on 2026-12-25, in its real Apple Health store with made-up numbers (iOS 27.3 and 620 days; section 5 names its own), `[UNVERIFIED]` is not checked yet. HRV has its own notes: `docs/HEALTH-HRV.md`.

The parts: `HealthExportSource` (one band's stored days as samples, and the ledger), `HealthExportMapping` and `HealthExportPlan` (no store, no HealthKit), `HealthExporter` (one run), `HealthExportService` (when, and what the screen shows), `HealthKitWriter` (the only file that calls HealthKit).

## 1. What is written

The source is the stored rows the screens show, not the band's raw files, so imported days need nothing special.

| Kind | Samples |
|---|---|
| Steps | One a minute. Where the day's total is higher than its minutes, the rest is one sample over the longest stretch without any record (without minutes, the whole day), but only when it comes to a step a minute there or more (section 5) |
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

The iPhone counts steps too. Apple Health doesn't add the two up, so Freeband writes what the band counted and doesn't read the iPhone's steps.

**How Apple Health adds up two sources.** `[MEASURED]` in the simulators of iOS 26.5 and 27.3 on 2026-12-25, with the same numbers in both for everything in the table. The changed order, the edges of the quarters and the sample of 0 steps were tried on 27.3 only. Two small apps wrote steps with made-up numbers: "phone" stands for the iPhone, "band" for Freeband.

- A day's total is made in quarters of an hour (0, 15, 30, 45). In each quarter only the higher source that has a sample there counts, with everything it has in that quarter; the other source is left out, also where the two don't touch. A sample that reaches over several quarters is split by time.
- The source added last is the higher one, whichever app asks. The Health app shows the same order under Steps › Data Sources & Access, and Apple describes it ([Apple Support](https://support.apple.com/en-us/108779)): a new app goes to the top, above the iPhone.
- Totals follow the order in the Health app: with "phone" dragged to the top there, past days gave the numbers of "phone higher" at once, to both apps.
- Hourly totals follow the same quarters. Asked for single minutes, HealthKit compares minute by minute, so an app that adds up minutes gets another number than the day's total.
- Samples of one source that overlap each other are added up. A sample of 0 steps counts as having something.

| Phone | Band | Band higher | Phone higher |
|---|---|---|---|
| 100 in minute 0 | 80 in minute 10 | 80 | 100 |
| 100 in minutes 0-10 | 60 in minutes 5-15 | 60 | 100 |
| 3 × 100, a minute each | 600 in 2 hours | 600 | 675 |
| 3 walks, 3000 | 5000 in one sample for the day | 5000 | 7792 |
| A walk, 3000, then two more, 2000 | The first walk, 3000, by the minute | 5039 | 5000 |
| The same | The same and 2000 in one sample over 4 hours | 5039 | 6750 |
| The same | The same and 37 in one sample over 4 hours | **3076** | 5032 |

The 39 steps too many are the end of a phone sample that reaches into the next quarter.

**What that means for the samples.**

- Minutes are right as they are, whichever source is higher: a walk with both counts once, a walk with only one of them counts too. So nothing has to be read from the iPhone, and Freeband still asks for write access only.
- The rest of a day's total (section 1) was the problem: as the higher source, a few steps over hours push out every walk the iPhone counted in that time (the last row). Imported days have such small rests now and then, over many hours. A rest of less than a step a minute is therefore not written. Such a day has a few steps fewer in Apple Health than in Freeband.
- A larger rest means that minutes got lost while the band was worn, for example because Mi Fitness took the file. It is written: the band's count then stands for that time, and the day has its total also when the iPhone was at home.

**What stays.**

- When the iPhone is the higher source (the order was changed, or a new iPhone was added later), a day with a large rest or without minutes counts too much, like the 6750 and 7792 above. Freeband can't see the order. To put it right: Health › Steps › Data Sources & Access › Edit, and Freeband to the top.
- In a quarter where the band has only a few steps and the iPhone many (the band taken off in the middle of a walk), the band's few count.
- An app that adds up the samples itself counts both. `[CODE]` A sample query returns every sample ([HKSampleQuery](https://developer.apple.com/documentation/healthkit/hksamplequery)).
- `[UNVERIFIED]` The same on an iPhone with its own step counter: the simulator has none.

`HealthExportMapping.steps` alone decides which step samples a day gets, without a store or HealthKit. `ios/tests/health-export/main.swift` has the rule above, checks it against these numbers, and uses it on days with both. After a change raise `HealthExportSource.version`: every day is then looked at again, and samples that are no longer wanted are removed.

## 6. To check on an iPhone

`[MEASURED]` on an iPhone with a Smart Band 9 on 2026-12-25 (build 212, signed with Feather, a certificate that has HealthKit): the first export wrote 743 entries of 5 days in 0.3 s, a repeat right after it wrote none, and "Check for duplicates" found 743 of 743, none twice. The time asleep and the end of the night in the Health app were the ones in Freeband.

- [x] The time and the counts of a first export and of a repeat right after it.
- [x] A run cut short by closing the app, then finished: "Check for duplicates" finds none.
- [x] Active calories in Health hour by hour are Freeband's minutes, with no flat line.
- [ ] After reinstalling and restoring a backup: whether iOS still takes the old entries for this app's own.
- [x] The Steps total in Health on a day with iPhone and band steps: close to Freeband's, plus walks with only the iPhone, and never the sum of both.
- [ ] A copy signed without the entitlement: it starts, syncs, and says so.

`[MEASURED]` on 2026-12-29 (build 236), a day with the band worn and the iPhone carried, Freeband above the iPhone for steps: Health had 3,265 steps and Freeband 3,173. In the hour from 19:00 Freeband's entries added up to 185 and the iPhone's to 254, and Health counted 185.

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
