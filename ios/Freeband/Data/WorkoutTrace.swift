import Foundation

// A workout's series over time, as its page draws them, from its detail file (docs/ACTIVITY.md
// 6.7). Foundation only: ios/tests/ingest compiles it with ActivityFiles.swift and Analytics.

struct WorkoutTrace: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        let date: Date
        let value: Double
        /// Points of one unbroken stretch share it; a pause, or a stretch without readings,
        /// starts a new one.
        let line: Int
    }

    /// One kilometre as the band marked it, or what was left after the last one.
    struct Split: Equatable, Sendable {
        /// 1 for the first.
        let number: Int
        let meters: Double
        /// Time moving: pauses are not counted.
        let seconds: Int
        let heartRate: Int?
        /// False for the last, shorter part.
        let isWhole: Bool

        var secondsPerKm: Int { meters > 0 ? Int((Double(seconds) * 1000 / meters).rounded()) : 0 }
    }

    /// Beats per minute.
    var heartRate: [Point] = []
    /// Seconds per kilometre.
    var pace: [Point] = []
    /// Kilometres an hour.
    var speed: [Point] = []
    var splits: [Split] = []

    var isEmpty: Bool { heartRate.isEmpty && pace.isEmpty && speed.isEmpty && splits.isEmpty }

    /// A series is drawn with about this many points at most.
    static let points = 240
    /// Slower than this (30 minutes a kilometre) is standing, not a pace.
    static let slowestPace = 1800
    /// Pace from the distance is averaged over at least this long: the distance of single
    /// seconds comes in bursts.
    static let paceFromDistanceSeconds = 20
    /// Records this far apart or more belong to separate stretches.
    static let pauseSeconds: TimeInterval = 3
    /// What is left after the last whole kilometre counts as a part from this distance on.
    static let shortestPart = 100.0

    private typealias Record = (date: Date, second: WorkoutDetails.Second)

    /// Nil when the bytes are not a detail file that can be read, or have nothing to draw.
    init?(file: Data) {
        guard case let .workoutDetails(details) = ActivityParser.parse(file).payload else { return nil }
        self.init(details)
        if isEmpty { return nil }
    }

    init(_ details: WorkoutDetails) {
        var stretches: [[Record]] = []
        for segment in details.segments.sorted(by: { $0.start < $1.start }) where !segment.seconds.isEmpty {
            let records: [Record] = segment.seconds.enumerated().map {
                (segment.start.addingTimeInterval(TimeInterval($0.offset)), $0.element)
            }
            if let last = stretches.last?.last, segment.start.timeIntervalSince(last.date) < Self.pauseSeconds {
                stretches[stretches.count - 1] += records
            } else {
                stretches.append(records)
            }
        }
        let all = stretches.flatMap { $0 }
        let width = max(1, (all.count + Self.points - 1) / Self.points)

        heartRate = Self.series(stretches, width: width) { seconds in
            Self.mean(seconds.compactMap { ValidRange.hr($0.heartRate).map(Double.init) })
        }

        if all.contains(where: { $0.second.speedTenthsKmh != nil }) {
            if all.contains(where: { ($0.second.speedTenthsKmh ?? 0) > 0 }) {
                speed = Self.series(stretches, width: width) { seconds in
                    Self.mean(seconds.compactMap { $0.speedTenthsKmh.map { Double($0) / 10 } })
                }
            }
        } else if all.contains(where: { $0.second.paceSecPerKm != nil }) {
            // The band's own pace, averaged as speed.
            pace = Self.series(stretches, width: width) { seconds in
                Self.mean(seconds.compactMap { $0.paceSecPerKm }.filter { $0 <= Self.slowestPace }.map { 1000 / Double($0) })
                    .map { 1000 / $0 }
            }
        } else if all.contains(where: { ($0.second.distanceDm ?? 0) > 0 }) {
            pace = Self.series(stretches, width: max(width, Self.paceFromDistanceSeconds)) { seconds in
                Self.mean(seconds.compactMap { $0.distanceDm.map { Double($0) / 10 } })
                    .flatMap { $0 >= 1000 / Double(Self.slowestPace) ? 1000 / $0 : nil }
            }
        }

        splits = Self.splits(all)
    }

    private static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// `value` over every `width` seconds of each stretch, at the middle of those seconds. A
    /// last piece under half as long joins the one before it.
    private static func series(_ stretches: [[Record]], width: Int, value: ([WorkoutDetails.Second]) -> Double?) -> [Point] {
        var out: [Point] = []
        var line = 0
        for stretch in stretches {
            var broken = true
            var from = 0
            while from < stretch.count {
                var to = min(from + width, stretch.count)
                if stretch.count - to < width / 2 { to = stretch.count }
                let piece = stretch[from ..< to]
                from = to
                guard let found = value(piece.map(\.second)), let first = piece.first, let last = piece.last else {
                    broken = true
                    continue
                }
                if broken {
                    line += 1
                    broken = false
                }
                let middle = first.date.addingTimeInterval(last.date.timeIntervalSince(first.date) / 2)
                out.append(Point(date: middle, value: found, line: line))
            }
        }
        return out
    }

    /// Nothing unless the band marked at least one kilometre.
    private static func splits(_ records: [Record]) -> [Split] {
        guard records.contains(where: { $0.second.kilometreReached }) else { return [] }
        let measured = records.contains { $0.second.distanceDm != nil }
        var out: [Split] = []
        var seconds = 0, decimetres = 0
        var beats: [Double] = []
        func close(whole: Bool) {
            out.append(Split(number: out.count + 1, meters: measured ? Double(decimetres) / 10 : 1000, seconds: seconds,
                             heartRate: mean(beats).map { Int($0.rounded()) }, isWhole: whole))
            seconds = 0
            decimetres = 0
            beats = []
        }
        for (_, second) in records {
            seconds += 1
            decimetres += second.distanceDm ?? 0
            if let hr = ValidRange.hr(second.heartRate) { beats.append(Double(hr)) }
            if second.kilometreReached { close(whole: true) }
        }
        if measured, Double(decimetres) / 10 >= shortestPart { close(whole: false) }
        return out
    }
}
