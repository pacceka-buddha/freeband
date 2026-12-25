import Foundation
import SwiftData

/// What Freeband wrote to Apple Health, one row per band and UTC day (docs/APPLE-HEALTH.md). It
/// stays when a band's data is deleted, because the entries in Apple Health stay too.
@Model
final class HealthExportDay {
    var namespace: UUID = UUID()
    /// Days since 1970-01-01 in UTC: where a sample belongs depends on nothing but its start.
    var utcDay: Int = 0
    /// HealthExportEntry.pack: every entry with its version and whether HealthKit confirmed it.
    var entries: Data = Data()
    /// The stored data this day was last brought in line with, so days that didn't change are skipped.
    var stamp: Int64 = 0
    /// HealthExportKind.mask of the kinds that are done for `stamp`.
    var kinds: Int = 0

    init(namespace: UUID, utcDay: Int) {
        self.namespace = namespace
        self.utcDay = utcDay
    }
}

@Model
final class HealthExportSettings {
    var enabled: Bool = false
    var everEnabled: Bool = false
    /// Days that only come from an import go to Apple Health too.
    var withImported: Bool = false
    var lastSuccess: Date?
    /// When data was last deleted here. A band added after that starts there: older entries may
    /// still be in Apple Health under a name nothing here remembers.
    var suppressBefore: Date?
    /// The version new entries get. Higher after a reinstall or a fresh start, so that they win over
    /// whatever Apple Health still knows under the same identifiers.
    var firstVersion: Int = 1
    /// JSON of the latest HealthExportRuns.
    var runs: Data = Data()

    init() {}

    static func current(_ context: ModelContext) throws -> HealthExportSettings {
        if let row = try context.fetch(FetchDescriptor<HealthExportSettings>()).first { return row }
        let row = HealthExportSettings()
        context.insert(row)
        return row
    }

    /// Unix time: above every version given out before.
    func raiseVersions(_ now: Date = Date()) { firstVersion = max(firstVersion + 1, Int(now.timeIntervalSince1970)) }
}
