import Foundation

/// All callers run on the main actor. Settle only the day whose request was accepted.
struct SummaryDelivery {
    private(set) var pending: Int?

    mutating func begin(day: Int, lastAccepted: Int?) -> Bool {
        guard pending == nil, lastAccepted != day else { return false }
        pending = day
        return true
    }

    mutating func finish(accepted: Bool) -> Int? {
        defer { pending = nil }
        return accepted ? pending : nil
    }
}

/// When a sync nobody asked for may run (docs/STAY-CONNECTED.md section 4.1).
struct BackgroundSyncPolicy {
    /// The last complete sync is older than this,
    static let after: TimeInterval = 60 * 60
    /// and the last attempt is, so a band that can't be synced isn't asked on every event.
    static let retry: TimeInterval = 15 * 60

    static func isDue(lastSync: Date?, lastAttempt: Date, now: Date) -> Bool {
        if let lastSync, now.timeIntervalSince(lastSync) < after { return false }
        return now.timeIntervalSince(lastAttempt) >= retry
    }
}

/// Whether the night is over, so its summary may go out (docs/STAY-CONNECTED.md section 4.1).
/// A sync in the middle of the night brings a night that ends too early, and the summary is sent
/// once a day. The numbers are choices, not measured.
struct MorningSummaryPolicy {
    static let settle: TimeInterval = 30 * 60
    static let steps = 100
    /// For someone who stays in bed after waking up.
    static let limit: TimeInterval = 3 * 60 * 60

    /// `sleepEnd`: the end of the latest sleep that counts for today. `asleep`: what the band last
    /// said about itself; not every band says it.
    static func nightIsOver(sleepEnd: Date?, stepsSince: Int, asleep: Bool, now: Date) -> Bool {
        if asleep { return false }
        guard let sleepEnd else { return true }
        let awake = now.timeIntervalSince(sleepEnd)
        return awake >= limit || (awake >= settle && stepsSince >= steps)
    }
}

/// When the low battery alert goes out (docs/STAY-CONNECTED.md section 4.2): once per discharge,
/// for each band. The numbers are choices, not measured. What has been sent is kept in `store`,
/// so it holds after a restart.
struct LowBatteryAlerts {
    static let limits = [10, 15, 20, 30]
    static let defaultLimit = 20
    /// Armed again this far above the limit.
    static let recharge = 10

    /// Holds the limit the alert of this discharge went out at; nothing while armed.
    static func key(_ band: UUID) -> String { "lowBatteryAlerted.\(band.uuidString)" }

    let store: UserDefaults
    /// Bands whose notification iOS hasn't answered for yet.
    private var sending: Set<UUID> = []

    init(store: UserDefaults) { self.store = store }

    /// A level just read from `band`; `limit` is nil while the alert is off. True: send the
    /// notification, then call `finished`.
    mutating func reading(_ band: UUID, level: Int, charging: Bool, limit: Int?) -> Bool {
        let key = Self.key(band)
        // Far enough above the limit that this same reading can't be due an alert.
        if let at = store.object(forKey: key) as? Int, level >= max(at, limit ?? at) + Self.recharge {
            store.removeObject(forKey: key)
        }
        guard let limit, store.object(forKey: key) == nil, !charging, level <= limit else { return false }
        return sending.insert(band).inserted
    }

    /// Only an alert iOS accepted counts; otherwise the next reading tries again.
    mutating func finished(_ band: UUID, limit: Int, accepted: Bool) {
        sending.remove(band)
        if accepted { store.set(limit, forKey: Self.key(band)) }
    }
}

/// Keeps a background expiration handler from stopping a later, unrelated session.
struct SessionPolicy {
    static func owns(_ token: Int, current: Int, busy: Bool) -> Bool {
        busy && token == current
    }

    static func canShare(current: UUID?, requested: UUID?, ready: Bool, v2: Bool, normal: Bool) -> Bool {
        normal && v2 && ready && current != nil && current == requested
    }

    static func shortcutReady(busy: Bool, checking: Bool, cancelled: Bool) -> Bool {
        !busy && !checking && !cancelled
    }
}

struct MessageReceipt {
    private var sequence: UInt8?
    private(set) var confirmed = false

    mutating func expect(_ value: UInt8) {
        sequence = value
        confirmed = false
    }

    mutating func receive(_ value: UInt8) -> Bool {
        guard sequence == value, !confirmed else { return false }
        confirmed = true
        return true
    }
}

enum SharingState: String {
    case offline, unknown, unconfirmed, authorized

    init(bluetooth: Bool, authorized: Bool?) {
        guard bluetooth else { self = .offline; return }
        switch authorized {
        case nil: self = .unknown
        case false?: self = .unconfirmed
        case true?: self = .authorized
        }
    }
}

/// The file-transfer deadline is independent of the sync's short pulse sample.
struct SyncPulse {
    static let budget: TimeInterval = 12
    static let grace: TimeInterval = 8
    enum Action { case wait, stopStream, finish, armGrace }
    private var ended = false
    private var waiting = false

    mutating func update(filesDone: Bool, valid: Bool = false, timedOut: Bool = false) -> Action {
        let wasEnded = ended
        if valid || timedOut { ended = true }
        if filesDone && ended { return .finish }
        if ended && !wasEnded { return .stopStream }
        if filesDone && !waiting {
            waiting = true
            return .armGrace
        }
        return .wait
    }
}

struct SharingConsent {
    let selected: UUID

    func mayRequest(connected: UUID, sharing: SharingState, foreground: Bool, busy: Bool) -> Bool {
        selected == connected && sharing == .unconfirmed && foreground && !busy
    }
}
