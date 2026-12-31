import Charts
import SwiftData
import SwiftUI

// Workouts the band recorded (docs/ACTIVITY.md 6.6 and 6.7): the day's list on Today, and one
// workout's facts with its series over time.

extension Workout {
    var sportName: String {
        switch sport {
        case "outdoor_running": String(localized: "Outdoor run", comment: "Workout sport")
        case "trail_running": String(localized: "Trail run", comment: "Workout sport")
        case "treadmill": String(localized: "Treadmill", comment: "Workout sport")
        case "walking": String(localized: "Walk", comment: "Workout sport")
        case "outdoor_walking": String(localized: "Outdoor walk", comment: "Workout sport")
        case "indoor_walking": String(localized: "Indoor walk", comment: "Workout sport")
        case "hiking": String(localized: "Hike", comment: "Workout sport")
        case "trekking": String(localized: "Trek", comment: "Workout sport")
        case "outdoor_cycling": String(localized: "Outdoor ride", comment: "Workout sport")
        case "indoor_cycling": String(localized: "Indoor ride", comment: "Workout sport")
        case "freestyle": String(localized: "Free training", comment: "Workout sport")
        case "indoor_fitness": String(localized: "Indoor fitness", comment: "Workout sport")
        case "hiit": String(localized: "HIIT", comment: "Workout sport")
        case "rowing": String(localized: "Rowing", comment: "Workout sport")
        case "elliptical": String(localized: "Elliptical", comment: "Workout sport")
        default: String(localized: "Workout", comment: "Activity file kind")
        }
    }

    var symbol: String {
        switch sport {
        case "outdoor_running", "trail_running", "treadmill": "figure.run"
        case "walking", "outdoor_walking", "indoor_walking": "figure.walk"
        case "hiking", "trekking": "figure.hiking"
        case "outdoor_cycling": "figure.outdoor.cycle"
        case "indoor_cycling": "figure.indoor.cycle"
        case "rowing": "figure.rower"
        case "elliptical": "figure.elliptical"
        case "hiit": "figure.highintensity.intervaltraining"
        default: "figure.mixed.cardio"
        }
    }

    var durationText: String { FBFormat.duration(minutes: Double(activeSeconds) / 60) }

    /// Kilometres or miles, as Settings > Units has them.
    var distanceText: String? {
        distanceMeters.map {
            Measurement(value: Double($0), unit: UnitLength.meters)
                .formatted(.measurement(width: .abbreviated, usage: .road, numberFormatStyle: .number.precision(.fractionLength(0 ... 2)))
                    .locale(UnitSetting.current.locale))
        }
    }

    static func kcal(_ value: Int?) -> String? {
        value.map { "\(FBFormat.number($0)) \(String(localized: "kcal"))" }
    }

    /// Seconds per kilometre as "5:42 /km", or per mile as "9:10 /mi".
    static func pace(_ secondsPerKm: Int?, miles: Bool = UnitSetting.current.usesMiles) -> String? {
        secondsPerKm.map {
            let time = Duration.seconds(miles ? (Double($0) * 1.609344).rounded() : Double($0)).formatted(.time(pattern: .minuteSecond))
            return miles ? String(localized: "\(time) /mi", comment: "Pace: minutes and seconds per mile")
                : String(localized: "\(time) /km", comment: "Pace: minutes and seconds per kilometre")
        }
    }

    static func speed(_ kmh: Double?) -> String? {
        kmh.map {
            Measurement(value: $0, unit: UnitSpeed.kilometersPerHour)
                .formatted(.measurement(width: .abbreviated, numberFormatStyle: .number.precision(.fractionLength(1)))
                    .locale(UnitSetting.current.locale))
        }
    }

    static func cadence(_ perMinute: Int?) -> String? {
        perMinute.map { String(localized: "\($0) spm", comment: "Cadence: steps per minute") }
    }
}

/// Today's "Workouts": one row per workout that starts on the shown day; nothing when there is none.
struct WorkoutsSection: View {
    @Query private var workouts: [Workout]

    init(bandID: UUID, day: DayKey) {
        let index = day.index
        _workouts = Query(filter: #Predicate<Workout> { $0.bandID == bandID && $0.dayIndex == index }, sort: \Workout.start)
    }

    var body: some View {
        if !workouts.isEmpty {
            VStack(alignment: .leading, spacing: FBSpace.xs) {
                SectionHeader(title: String(localized: "Workouts"))
                ListCard {
                    ForEach(workouts) { workout in
                        NavigationLink(value: Route.workout(fileID: workout.sourceFileID)) {
                            ListRow(title: workout.sportName,
                                    subtitle: [FBFormat.time(workout.start), workout.durationText].joined(separator: " · "),
                                    value: workout.distanceText ?? Workout.kcal(workout.calories ?? workout.totalCalories),
                                    systemImage: workout.symbol,
                                    showsDivider: workout.persistentModelID != workouts.last?.persistentModelID)
                        }
                        .buttonStyle(.fbRow)
                    }
                }
            }
        }
    }
}

/// One workout's summary, as the band wrote it, and its heart rate and pace over time when the
/// band's detail file is stored. Rows the band has no value for are left out.
struct WorkoutDetailView: View {
    @Query private var workouts: [Workout]
    @Query private var detailFiles: [ActivityBlob]
    @State private var trace: WorkoutTrace?

    init(bandID: UUID, fileID: String) {
        _workouts = Query(filter: #Predicate<Workout> { $0.bandID == bandID && $0.sourceFileID == fileID })
        _detailFiles = Query(ActivityBlob.workoutDetails(bandID: bandID, summary: fileID))
    }

    var body: some View {
        ScrollView {
            if let w = workouts.first {
                VStack(alignment: .leading, spacing: FBSpace.l) {
                    Text([FBFormat.dayTitle(w.start), FBFormat.span(w.start, w.end)].joined(separator: " · "))
                        .textStyle(.subhead)
                        .foregroundStyle(.textSecondary)
                    if ImportSource.isImported(w.sourceFileID) { ImportedLabel() }
                    group(nil, [
                        (String(localized: "Duration"), w.durationText),
                        (String(localized: "Distance"), w.distanceText),
                        (String(localized: "Steps"), w.steps.map { FBFormat.number($0) }),
                        (String(localized: "Active calories"), Workout.kcal(w.calories)),
                        (String(localized: "Total calories"), Workout.kcal(w.totalCalories)),
                    ])
                    group(String(localized: "Heart rate"), [
                        (String(localized: "Average"), w.hrAvg.map { FBFormat.bpm(Double($0)) }),
                        (String(localized: "Max"), w.hrMax.map { FBFormat.bpm(Double($0)) }),
                        (String(localized: "Min"), w.hrMin.map { FBFormat.bpm(Double($0)) }),
                    ], chart: heartRateChart)
                    group(String(localized: "Pace and cadence"), [
                        (String(localized: "Average pace"), Workout.pace(w.paceAvg)),
                        (String(localized: "Best pace"), Workout.pace(w.paceBest)),
                        (String(localized: "Average speed"), Workout.speed(w.speedAvg)),
                        (String(localized: "Top speed"), Workout.speed(w.speedMax)),
                        (String(localized: "Average cadence"), Workout.cadence(w.cadenceAvg)),
                        (String(localized: "Highest cadence"), Workout.cadence(w.cadenceMax)),
                    ], chart: paceChart)
                    group(String(localized: "Kilometres", comment: "Workout section: one row per kilometre"), splitFacts)
                    group(String(localized: "Training"), [
                        (String(localized: "Aerobic effect"), w.aerobicEffect.map { FBFormat.number($0, fraction: 1) }),
                        (String(localized: "Anaerobic effect"), w.anaerobicEffect.map { FBFormat.number($0, fraction: 1) }),
                        (String(localized: "Training load"), w.load.map { FBFormat.number($0) }),
                        (String(localized: "VO₂ max"), w.vo2max.map { FBFormat.number($0) }),
                        (String(localized: "Recovery time"), w.recoveryHours.map { FBFormat.duration(minutes: Double($0) * 60) }),
                    ])
                }
                .padding(.horizontal, FBSpace.gutter)
                .padding(.bottom, FBSpace.xl)
            }
        }
        .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-freeband-bottom") ? .bottom : .top)
        .fbScreen()
        .navigationTitle(workouts.first?.sportName ?? String(localized: "Workout", comment: "Activity file kind"))
        .navigationBarTitleDisplayMode(.inline)
        // Again when a later sync brings the file, or a longer copy of it.
        .task(id: detailFiles.first?.fetchedAt) {
            guard let file = detailFiles.first?.data else {
                trace = nil
                return
            }
            let read = await Task.detached(priority: .userInitiated) { WorkoutTrace(file: file) }.value
            if !Task.isCancelled { trace = read }
        }
    }

    private var heartRateChart: WorkoutChart? {
        guard let points = trace?.heartRate, !points.isEmpty else { return nil }
        return WorkoutChart(title: String(localized: "Heart rate"), points: points, tint: .heart,
                            format: { FBFormat.bpm($0) })
    }

    /// Cycling records a speed; walking and running a pace, drawn with the faster one higher.
    private var paceChart: WorkoutChart? {
        let miles = UnitSetting.current.usesMiles
        if let points = trace?.speed, !points.isEmpty {
            return WorkoutChart(title: String(localized: "Speed", comment: "Workout chart"),
                                points: points.map { .init(date: $0.date, value: miles ? $0.value / 1.609344 : $0.value, line: $0.line) },
                                tint: .textPrimary,
                                format: { Workout.speed(miles ? $0 * 1.609344 : $0) ?? "" })
        }
        guard let points = trace?.pace, !points.isEmpty else { return nil }
        // Plotted in the unit shown, so that the axis has round times.
        let perUnit = miles ? 1.609344 : 1
        return WorkoutChart(title: String(localized: "Pace", comment: "Workout chart"),
                            points: points.map { .init(date: $0.date, value: $0.value * perUnit, line: $0.line) },
                            tint: .textPrimary,
                            format: { Workout.pace(Int(($0 / perUnit).rounded())) ?? "" }, lowerIsUp: true)
    }

    /// The band marks kilometres, so these rows stay in kilometres and metres with any unit setting.
    private var splitFacts: [(label: String, value: String?)] {
        (trace?.splits ?? []).map { split in
            let label = split.isWhole
                ? String(localized: "Kilometre \(split.number)", comment: "Workout split: the first, second... kilometre")
                : Measurement(value: split.meters.rounded(), unit: UnitLength.meters)
                    .formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                            numberFormatStyle: .number.precision(.fractionLength(0)))
                        .locale(UnitSetting.current.locale))
            let value = [Workout.pace(split.secondsPerKm, miles: false), split.heartRate.map { FBFormat.bpm(Double($0)) }]
                .compactMap { $0 }.joined(separator: " · ")
            return (label, value)
        }
    }

    @ViewBuilder private func group(_ title: String?, _ facts: [(label: String, value: String?)],
                                    chart: WorkoutChart? = nil) -> some View {
        let shown = facts.filter { $0.value != nil }
        if !shown.isEmpty || chart != nil {
            VStack(alignment: .leading, spacing: FBSpace.xs) {
                if let title { SectionHeader(title: title) }
                if let chart { Card { chart } }
                if !shown.isEmpty {
                    Card {
                        VStack(spacing: FBSpace.s) {
                            ForEach(shown, id: \.label) { factRow($0.label, $0.value ?? "") }
                        }
                    }
                }
            }
        }
    }

    /// At large text sizes a long value goes under its label instead of being cut off.
    private func factRow(_ label: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            FactRow(label, value)
            VStack(alignment: .leading) {
                Text(label).textStyle(.subhead).foregroundStyle(.textSecondary)
                Text(value).textStyle(.figureS).foregroundStyle(.textPrimary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

/// One series over the workout's time. The line breaks at pauses; a tap or a sideways drag
/// reads one point.
private struct WorkoutChart: View {
    let title: String
    let points: [WorkoutTrace.Point]
    let tint: Color
    let format: (Double) -> String
    /// Pace: fewer seconds per kilometre or mile is drawn higher.
    var lowerIsUp = false

    @State var selected: Date?
    @ScaledMetric(relativeTo: .caption) var height: CGFloat = 140

    var body: some View {
        let values = points.map(\.value)
        let low = values.min() ?? 0
        let high = values.max() ?? 1
        let pad = max((high - low) * 0.1, lowerIsUp ? 10 : 2)
        // Pace ticks on whole quarters, halves and minutes.
        let step = [15.0, 30, 60, 120, 300].first { (high - low + 2 * pad) / $0 <= 3 } ?? 600
        let picked = selected.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
        // A stretch of a single point has no line to draw.
        let alone = Set(Dictionary(grouping: points, by: \.line).filter { $0.value.count == 1 }.keys)
        VStack(alignment: .leading, spacing: FBSpace.xs) {
            Text(picked.map { "\(FBFormat.time($0.date)) · \(format($0.value))" } ?? title)
                .textStyle(.subhead)
                .monospacedDigit()
                .foregroundStyle(picked == nil ? Color.textSecondary : Color.textPrimary)
            Chart {
                ForEach(points, id: \.date) { point in
                    LineMark(x: .value(String(localized: "Time"), point.date), y: .value(title, plotted(point.value)),
                             series: .value("Run", point.line))
                        .foregroundStyle(tint)
                        .lineStyle(StrokeStyle(lineWidth: FBStroke.chartLine))
                    if alone.contains(point.line) {
                        PointMark(x: .value(String(localized: "Time"), point.date), y: .value(title, plotted(point.value)))
                            .foregroundStyle(tint)
                            .symbolSize(12)
                    }
                }
                if let picked {
                    RuleMark(x: .value(String(localized: "Time"), picked.date))
                        .foregroundStyle(.hairlineStrong)
                    PointMark(x: .value(String(localized: "Time"), picked.date), y: .value(title, plotted(picked.value)))
                        .foregroundStyle(tint)
                }
            }
            .chartYScale(domain: lowerIsUp ? -(high + pad) ... -(low - pad) : (low - pad) ... (high + pad))
            .chartXAxis {
                AxisMarks(values: [points.first?.date, points.last?.date].compactMap { $0 }) { value in
                    AxisValueLabel(anchor: value.index == 0 ? .topLeading : .topTrailing) {
                        if let date = value.as(Date.self) {
                            Text(FBFormat.time(date)).font(.fb(.caption)).foregroundStyle(.textSecondary)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: lowerIsUp ? .stride(by: step) : .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: FBStroke.hairline)).foregroundStyle(.hairline)
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(axisLabel(abs(v))).font(.fb(.caption)).foregroundStyle(.textSecondary)
                        }
                    }
                }
            }
            .inspectDates { selected = $0 }
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("-freeband-pick"), !points.isEmpty { selected = points[points.count / 3].date }
            }
            .frame(height: height)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(String(localized: "From \(format(low)) to \(format(high))",
                                            comment: "Chart range for VoiceOver: two formatted values")))
        }
    }

    private func plotted(_ value: Double) -> Double { lowerIsUp ? -value : value }

    /// Pace ticks as minutes and seconds, the rest as whole numbers.
    private func axisLabel(_ value: Double) -> String {
        lowerIsUp ? Duration.seconds(value.rounded()).formatted(.time(pattern: .minuteSecond)) : FBFormat.number(value)
    }
}
