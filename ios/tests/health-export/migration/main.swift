import Foundation
import SwiftData

// A store written before the Apple Health export opens with what it had. test.sh builds this twice:
// with the models as they were (OLD) and as they are.

@main struct Migration {
    @MainActor static func main() throws {
        let before: [any PersistentModel.Type] = [Band.self, Sample.self, Webhook.self, ActivityBlob.self, MinuteDay.self, DaySummary.self,
                                                  SleepRecord.self, SleepRR.self, ManualReading.self, DailyScore.self, Workout.self, ImportedDay.self]
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        #if OLD
        let container = try ModelContainer(for: Schema(before), configurations: ModelConfiguration(url: url))
        container.mainContext.insert(Band(name: "Band 10 Pro", mac: "AA:BB:CC:DD:5E:6F"))
        try container.mainContext.save()
        #else
        let container = try ModelContainer(for: Schema(before + [HealthExportDay.self, HealthExportSettings.self]), configurations: ModelConfiguration(url: url))
        let bands = try container.mainContext.fetch(FetchDescriptor<Band>())
        guard bands.count == 1, bands[0].name == "Band 10 Pro", bands[0].healthExportNamespace == nil else { fatalError("the band is gone") }
        bands[0].healthExportNamespace = UUID()
        container.mainContext.insert(HealthExportDay(namespace: UUID(), utcDay: 20_000))
        try container.mainContext.save()
        print("ok   a store from before the export opens")
        #endif
    }
}
