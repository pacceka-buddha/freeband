import Foundation

var checks = 0
func check(_ answer: Bool, _ name: String) {
    if !answer { print("FAIL", name); exit(1) }
    checks += 1
}
var summary = SummaryDelivery()
check(summary.begin(day: 10, lastAccepted: nil), "first submission")
check(!summary.begin(day: 10, lastAccepted: nil), "concurrent duplicate")
check(summary.finish(accepted: false) == nil, "denied or scheduling error")
check(summary.begin(day: 10, lastAccepted: 9), "same-day retry")
check(summary.finish(accepted: true) == 10, "persist accepted day")
check(!summary.begin(day: 10, lastAccepted: 10), "already accepted")
check(summary.begin(day: 11, lastAccepted: 10), "next day")
check(!SessionPolicy.owns(1, current: 2, busy: true), "stale expiration")
check(!SessionPolicy.owns(1, current: 1, busy: false), "already finished")
check(SessionPolicy.owns(1, current: 1, busy: true), "same task")
let band = UUID()
for flags in 0..<16 {
    let result = SessionPolicy.canShare(current: band, requested: flags & 1 > 0 ? band : UUID(),
        ready: flags & 2 > 0, v2: flags & 4 > 0, normal: flags & 8 > 0)
    check(result == (flags == 15), "reuse \(flags)")
}
check(!SessionPolicy.canShare(current: nil, requested: nil, ready: true, v2: true, normal: true), "no target")
for flags in 0..<8 {
    check(SessionPolicy.shortcutReady(busy: flags & 1 > 0, checking: flags & 2 > 0, cancelled: flags & 4 > 0)
          == (flags == 0), "shortcut \(flags)")
}
var receipt = MessageReceipt()
check(!receipt.receive(0), "nothing sent")
receipt.expect(255)
check(!receipt.receive(254), "other packet")
check(receipt.receive(255), "ack")
check(!receipt.receive(255), "duplicate")
receipt.expect(0)
check(!receipt.confirmed && !receipt.receive(255) && receipt.receive(0), "sequence wrap")
check(SharingState(bluetooth: false, authorized: true) == .offline, "stale permission while offline")
check(SharingState(bluetooth: true, authorized: nil) == .unknown, "not connected")
check(SharingState(bluetooth: true, authorized: false) == .unconfirmed, "no confirmation")
check(SharingState(bluetooth: true, authorized: true) == .authorized, "permission only")
var empty = SyncPulse()
check(empty.update(filesDone: true) == .armGrace, "no packet ever arrived")
check(empty.update(filesDone: true) == .wait, "one grace timer")
check(empty.update(filesDone: true, timedOut: true) == .finish, "bounded wait without a packet")
var long = SyncPulse()
check(long.update(filesDone: false, valid: true) == .stopStream, "stop sampling, preserve transfer")
check(long.update(filesDone: false, valid: true) == .wait, "no repeated stop")
check(long.update(filesDone: true) == .finish, "finish after files")
var missing = SyncPulse()
check(missing.update(filesDone: false, timedOut: true) == .stopStream, "bound the stream during a long download")
check(missing.update(filesDone: true) == .finish, "no extra wait")
var late = SyncPulse()
check(late.update(filesDone: true) == .armGrace && late.update(filesDone: true, valid: true) == .finish, "late good reading")
let consent = SharingConsent(selected: band)
for flags in 0..<16 {
    let eligible = consent.mayRequest(connected: flags & 1 > 0 ? band : UUID(),
        sharing: flags & 2 > 0 ? .unconfirmed : .authorized, foreground: flags & 4 > 0, busy: flags & 8 > 0)
    check(eligible == (flags == 7), "consent \(flags)")
}
let now = Date(timeIntervalSince1970: 1_800_000_000)
func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
// Last sync and last attempt in minutes before now; nil: never.
for (sync, attempt, due) in [(nil, nil, true), (59.9, nil, false), (60, 15, true), (69, nil, true), (69, 14.9, false),
                             (nil, 14.9, false), (720, 16, true), (5, 720, false)] as [(Double?, Double?, Bool)] {
    check(BackgroundSyncPolicy.isDue(lastSync: sync.map(ago), lastAttempt: attempt.map(ago) ?? .distantPast, now: now) == due,
          "sync due \(sync ?? -1) \(attempt ?? -1)")
}
// A band that writes every 15 minutes through 24 hours: about one sync an hour, never two within one.
var lastSync = ago(0), syncs = 0
for minute in stride(from: 15.0, through: 1440, by: 15) {
    let at = now.addingTimeInterval(minute * 60)
    if BackgroundSyncPolicy.isDue(lastSync: lastSync, lastAttempt: lastSync, now: at) { lastSync = at; syncs += 1 }
}
check(syncs == 24, "hourly on the band's messages")
// The same band when every sync fails: every 15 minutes at most.
var attempts = 0, lastAttempt = Date.distantPast
for minute in 0..<120 {
    let at = now.addingTimeInterval(Double(minute) * 60)
    if BackgroundSyncPolicy.isDue(lastSync: nil, lastAttempt: lastAttempt, now: at) { lastAttempt = at; attempts += 1 }
}
check(attempts == 8, "failing syncs are spaced out")
// End of the sleep in minutes before now, steps since, what the band says: may the summary go out?
for (end, steps, asleep, over) in [(5, 0, false, false), (29.9, 5000, false, false), (30, 100, false, true), (30, 99, false, false),
                                   (90, 40, false, false), (179, 0, false, false), (180, 0, false, true), (-1, 900, false, false),
                                   (45, 900, true, false), (600, 900, true, false), (nil, 0, false, true)] as [(Double?, Int, Bool, Bool)] {
    check(MorningSummaryPolicy.nightIsOver(sleepEnd: end.map(ago), stepsSince: steps, asleep: asleep, now: now) == over,
          "night over \(end ?? -1) \(steps) \(asleep)")
}
print("PASS", checks)
