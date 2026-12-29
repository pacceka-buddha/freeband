import Foundation

/// The band's own heart rate and blood oxygen alerts (docs/CAPABILITIES.md §9.2a). They are
/// fields of the settings in `MiMonitoring`, so the same rule holds: change the band's own bytes,
/// keep every field that isn't being changed.
extension MiMonitoring {
    enum Alert: Hashable {
        case off
        /// On, at this limit. 0: the band says on but names no limit.
        case on(Int)
    }

    enum AlertKind: CaseIterable {
        case highHeartRate, lowHeartRate, lowSpO2

        var setting: Setting { self == .lowSpO2 ? .spo2 : .heartRate }

        /// The limits the sources list.
        var limits: [Int] {
            switch self {
            case .highHeartRate: [100, 110, 120, 130, 140, 150]
            case .lowHeartRate: [40, 45, 50]
            case .lowSpO2: [80, 85, 90]
            }
        }
    }

    /// The two settings a band may or may not have: 1 on, 2 off, 0 or missing not there.
    enum OptionalSwitch: Int {
        case irregularRhythm = 10
        case sleepBreathingRate = 11
    }

    /// nil when the band didn't report this alert.
    static func alert(_ body: Data, _ kind: AlertKind) -> Alert? {
        guard let f = PBFields(body) else { return nil }
        switch kind {
        case .highHeartRate:
            guard f.varint(3) != nil || f.varint(4) != nil else { return nil }
            return alert(enabled: f.varint(3), limit: f.varint(4))
        case .lowHeartRate, .lowSpO2:
            guard let inner = f.bytes(kind == .lowSpO2 ? 4 : 8).flatMap(PBFields.init) else { return nil }
            return alert(enabled: inner.varint(1), limit: inner.varint(2))
        }
    }

    private static func alert(enabled: UInt64?, limit: UInt64?) -> Alert {
        enabled == 1 ? .on(Int(clamping: limit ?? 0)) : .off
    }

    /// The setting with one alert changed. Turning it off leaves the band's limit in place.
    static func alert(_ body: Data, _ kind: AlertKind, _ value: Alert) -> Data? {
        // A heart rate SET also needs what `heartRate(_:)` puts in and takes out.
        let base: Data? = kind.setting == .heartRate ? heartRate(body) : body
        guard let base, var f = PBFields(base) else { return nil }
        let enabled: UInt64 = value == .off ? 0 : 1
        var limit: UInt64?
        if case .on(let number) = value, number > 0 { limit = UInt64(number) }
        switch kind {
        case .highHeartRate:
            f.set(3, varint: enabled)
            if let limit { f.set(4, varint: limit) }
        case .lowHeartRate, .lowSpO2:
            let number = kind == .lowSpO2 ? 4 : 8
            var inner = PBFields()
            if let old = f.bytes(number) {
                // Bytes that can't be read are not replaced by a guess.
                guard let read = PBFields(old) else { return nil }
                inner = read
            }
            inner.set(1, varint: enabled)
            if let limit { inner.set(2, varint: limit) }
            // As in `spo2(_:mode:)`: field 1 of the blood oxygen setting is always there.
            if kind == .lowSpO2, f.varint(1) == nil { f.set(1, varint: 1) }
            f.set(number, bytes: inner.data)
        }
        return f.data
    }

    /// nil when the band doesn't have the setting.
    static func isOn(_ body: Data, _ which: OptionalSwitch) -> Bool? {
        switch PBFields(body)?.varint(which.rawValue) {
        case 1: true
        case 2: false
        default: nil
        }
    }

    /// nil (nothing to send) when the band doesn't have the setting.
    static func turn(_ body: Data, _ which: OptionalSwitch, on: Bool) -> Data? {
        guard isOn(body, which) != nil, let base = heartRate(body), var f = PBFields(base) else { return nil }
        f.set(which.rawValue, varint: on ? 1 : 2)
        return f.data
    }
}
