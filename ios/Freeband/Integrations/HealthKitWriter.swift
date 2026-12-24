import Foundation
import HealthKit

struct HealthExportWrite: Sendable {
    let sample: HealthExportSample
    let version: Int
}

/// What the export needs of Apple Health. Freeband asks for write access only; what `own` reads
/// back are the entries this app wrote, which an app sees without being allowed to read.
protocol HealthKitWriting: Sendable {
    var available: Bool { get }
    func status(for kind: HealthExportKind) -> HKAuthorizationStatus
    func requestAuthorization() async throws
    func save(_ writes: [HealthExportWrite]) async throws
    func delete(identifiers: [String], kind: HealthExportKind) async throws
    /// The sync identifiers of this app's entries that start in a span of time.
    func own(from: Date, to: Date) async throws -> [String]
    /// Deletes this app's entries that start in a span of time, whatever they are called.
    func deleteOwn(from: Date, to: Date) async throws
}

struct HealthKitWriter: HealthKitWriting {
    /// Made at first use, so that a copy that doesn't export never touches HealthKit.
    private static let shared = HKHealthStore()
    private var store: HKHealthStore { Self.shared }
    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    private func type(_ kind: HealthExportKind) -> HKSampleType {
        switch kind {
        case .steps: HKQuantityType(.stepCount)
        case .activeEnergy: HKQuantityType(.activeEnergyBurned)
        case .heartRate: HKQuantityType(.heartRate)
        case .restingHeartRate: HKQuantityType(.restingHeartRate)
        case .heartRateVariability: HKQuantityType(.heartRateVariabilitySDNN)
        case .oxygen: HKQuantityType(.oxygenSaturation)
        case .sleep: HKCategoryType(.sleepAnalysis)
        }
    }

    func status(for kind: HealthExportKind) -> HKAuthorizationStatus {
        store.authorizationStatus(for: type(kind))
    }

    func requestAuthorization() async throws {
        try await store.requestAuthorization(toShare: Set(HealthExportKind.allCases.map(type)), read: [])
    }

    enum WriterError: Error { case invalidSample }

    func save(_ writes: [HealthExportWrite]) async throws {
        try await store.save(writes.map { try object($0.sample, version: $0.version) })
    }

    private func object(_ sample: HealthExportSample, version: Int) throws -> HKSample {
        guard version > 0, sample.start <= sample.end else { throw WriterError.invalidSample }
        let metadata: [String: Any] = [HKMetadataKeySyncIdentifier: sample.identifier,
                                       HKMetadataKeySyncVersion: version]
        let object: HKSample
        switch sample.kind {
        case .steps:
            guard sample.value > 0, sample.start < sample.end else { throw WriterError.invalidSample }
            object = HKQuantitySample(type: HKQuantityType(.stepCount), quantity: HKQuantity(unit: .count(), doubleValue: Double(sample.value)),
                                      start: sample.start, end: sample.end, metadata: metadata)
        case .activeEnergy:
            guard sample.value > 0, sample.start < sample.end else { throw WriterError.invalidSample }
            object = HKQuantitySample(type: HKQuantityType(.activeEnergyBurned), quantity: HKQuantity(unit: .kilocalorie(), doubleValue: Double(sample.value)),
                                      start: sample.start, end: sample.end, metadata: metadata)
        case .heartRate, .restingHeartRate:
            guard ValidRange.heartRate.contains(sample.value) else { throw WriterError.invalidSample }
            let unit = HKUnit.count().unitDivided(by: .minute())
            object = HKQuantitySample(type: sample.kind == .heartRate ? HKQuantityType(.heartRate) : HKQuantityType(.restingHeartRate), quantity: HKQuantity(unit: unit, doubleValue: Double(sample.value)),
                                      start: sample.start, end: sample.end, metadata: metadata)
        case .heartRateVariability:
            guard sample.value >= 0, sample.start < sample.end else { throw WriterError.invalidSample }
            object = HKQuantitySample(type: HKQuantityType(.heartRateVariabilitySDNN), quantity: HKQuantity(unit: .secondUnit(with: .milli), doubleValue: Double(sample.value)),
                                      start: sample.start, end: sample.end, metadata: metadata)
        case .oxygen:
            guard ValidRange.spo2.contains(sample.value) else { throw WriterError.invalidSample }
            object = HKQuantitySample(type: HKQuantityType(.oxygenSaturation), quantity: HKQuantity(unit: .percent(), doubleValue: Double(sample.value) / 100),
                                      start: sample.start, end: sample.end, metadata: metadata)
        case .sleep:
            guard sample.start < sample.end, let rawStage = UInt8(exactly: sample.value),
                  let stage = StageKind(rawValue: rawStage) else { throw WriterError.invalidSample }
            let value: HKCategoryValueSleepAnalysis
            switch stage {
            case .awake: value = .awake
            case .light: value = .asleepCore
            case .deep: value = .asleepDeep
            case .rem: value = .asleepREM
            case .unknown: value = .asleepUnspecified
            case .notSleep: throw WriterError.invalidSample
            }
            object = HKCategorySample(type: HKCategoryType(.sleepAnalysis), value: value.rawValue,
                                      start: sample.start, end: sample.end, metadata: metadata)
        }
        return object
    }

    func delete(identifiers: [String], kind: HealthExportKind) async throws {
        guard identifiers.allSatisfy({ $0.hasPrefix("freeband.v1.") }) else { throw WriterError.invalidSample }
        let predicate = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: identifiers)
        _ = try await store.deleteObjects(of: type(kind), predicate: predicate)
    }

    private func ownEntries(from: Date, to: Date) -> NSPredicate {
        NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate),
        ])
    }

    func own(from: Date, to: Date) async throws -> [String] {
        var found: [String] = []
        for kind in HealthExportKind.allCases {
            let entries = HKSamplePredicate<HKSample>.sample(type: type(kind), predicate: ownEntries(from: from, to: to))
            let query = HKSampleQueryDescriptor(predicates: [entries], sortDescriptors: [])
            found += try await query.result(for: store).map { $0.metadata?[HKMetadataKeySyncIdentifier] as? String ?? "" }
        }
        return found
    }

    func deleteOwn(from: Date, to: Date) async throws {
        for kind in HealthExportKind.allCases {
            _ = try await store.deleteObjects(of: type(kind), predicate: ownEntries(from: from, to: to))
        }
    }
}

extension Error {
    private var healthCode: HKError.Code? {
        let error = self as NSError
        return error.domain == HKErrorDomain ? HKError.Code(rawValue: error.code) : nil
    }

    /// iOS turned the app itself away: this copy isn't signed for HealthKit. Someone who refuses
    /// in the permission dialog causes no error.
    var isMissingHealthEntitlement: Bool { healthCode == .errorAuthorizationDenied }

    /// Nothing else can be written now either, a locked iPhone for example.
    var stopsHealthExport: Bool {
        [.errorDatabaseInaccessible, .errorHealthDataUnavailable, .errorHealthDataRestricted].contains(healthCode)
    }
}
