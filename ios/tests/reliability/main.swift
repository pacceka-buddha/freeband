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
// The low battery alert (docs/STAY-CONNECTED.md section 4.2).
let suite = "freeband-low-battery-test"
let defaults = UserDefaults(suiteName: suite)!
defaults.removePersistentDomain(forName: suite)
var low = LowBatteryAlerts(store: defaults)
/// One reading; an alert is answered the way iOS would, `accepted` or not.
func feed(_ id: UUID, _ level: Int, charging: Bool = false, limit: Int? = 20, accepted: Bool = true) -> Bool {
    let send = low.reading(id, level: level, charging: charging, limit: limit)
    if send, let limit { low.finished(id, limit: limit, accepted: accepted) }
    return send
}
func restart() { low = LowBatteryAlerts(store: defaults) }
let first = UUID(), second = UUID()
check(!feed(first, 80), "well charged")
check(!feed(first, 21), "one above the limit")
check(feed(first, 20), "at the limit")
check(!feed(first, 19), "once")
restart()
check(!feed(first, 5), "once, also after a restart")
check(!feed(first, 29), "wavering under the re-arm level")
check(!feed(first, 18), "and back down")
check(!feed(first, 30, charging: true), "charged far enough, still on the charger")
check(feed(first, 20), "armed again by that charge")
check(!feed(first, 29) && !feed(first, 20), "one short of the re-arm level")
check(!feed(first, 100), "charged full")
restart()
check(feed(first, 3), "next discharge, under the limit at once")
// On the charger nothing is sent and nothing counts.
check(!feed(second, 8, charging: true), "on the charger")
check(!feed(second, 9, charging: true), "still on the charger")
check(feed(second, 9), "taken off still low")
// Each band has its own state: the first level ever seen may already be low.
let third = UUID()
check(feed(third, 4), "first level ever seen is low")
check(!feed(third, 4) && !feed(first, 3) && !feed(second, 9), "each band once")
check(!feed(UUID(), 55), "another band, not low")
check(!feed(first, 3), "back to the first band")
// Changing the limit.
let changed = UUID()
check(!feed(changed, 25, limit: 10), "above a low limit")
check(feed(changed, 25, limit: 30), "raised over the level, not yet alerted")
check(!feed(changed, 24, limit: 10) && !feed(changed, 39, limit: 10), "lowered after an alert: not armed by that")
check(!feed(changed, 9, limit: 10), "no second alert at the lower limit")
check(!feed(changed, 40, limit: 10), "charged past the old limit's re-arm level")
check(feed(changed, 10, limit: 10), "armed by that charge")
check(!feed(changed, 25, limit: 30), "raised after an alert, small charge: not armed")
check(!feed(changed, 9, limit: 30), "raised after an alert: no second one")
check(!feed(changed, 40, limit: 30) && feed(changed, 30, limit: 30), "armed above the raised limit")
// Off, and turned on later.
let off = UUID()
check(!feed(off, 5, limit: nil), "off")
check(feed(off, 5), "turned on: the next reading")
check(!feed(off, 5, limit: nil) && !feed(off, 5), "off and on again, same discharge")
check(!feed(off, 90, limit: nil), "charged while off")
check(feed(off, 15), "that charge armed it")
// Only an alert iOS accepted counts.
let refused = UUID()
check(feed(refused, 12, accepted: false), "refused")
restart()
check(feed(refused, 12), "tried again")
check(!feed(refused, 12), "accepted once")
let waiting = UUID()
check(low.reading(waiting, level: 10, charging: false, limit: 20), "on its way")
check(!low.reading(waiting, level: 10, charging: false, limit: 20), "not twice while iOS answers")
check(low.reading(UUID(), level: 10, charging: false, limit: 20), "another band meanwhile")
low.finished(waiting, limit: 20, accepted: false)
check(low.reading(waiting, level: 10, charging: false, limit: 20), "free again after a refusal")
check(LowBatteryAlerts.limits.contains(LowBatteryAlerts.defaultLimit), "the default is a choice")
defaults.removePersistentDomain(forName: suite)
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
