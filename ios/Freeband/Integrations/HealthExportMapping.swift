import Foundation

/// The band's records as Apple Health samples. The caller decides which records can be trusted
/// (HealthExportSource); what has no exact time is not in here.
enum HealthExportMapping {
    /// The day's steps, and the only place that chooses them (docs/APPLE-HEALTH.md, section 5): one
    /// sample a minute. Where the day's own total is higher than what the minutes add up to, the
    /// rest is one sample over the longest stretch without any record (without minutes, the whole
    /// day), so no minute is covered twice. In that stretch Apple Health then leaves out what the
    /// iPhone counted, so a rest of less than a step a minute is not written: a few steps would
    /// hide a walk. `end`: when the total was read, or the day's end.
    static func steps(_ series: MinuteSeries?, total: Int?, start: Date, end: Date, namespace: UUID) -> [HealthExportSample] {
        let elapsed = min(max(Int((end.timeIntervalSince(start) / 60).rounded(.up)), 0), MinuteSeries.slots)
        var samples: [HealthExportSample] = []
        var sum = 0
        var gap = 0 ..< 0, open = 0
        for minute in 0 ..< MinuteSeries.slots {
            if let series, series.hasRecord(minute) {
                open = minute + 1
                guard let steps = series.steps[minute], steps > 0 else { continue }
                sum += steps
                let time = start.addingTimeInterval(TimeInterval(minute * 60))
                samples.append(.init(namespace: namespace, kind: .steps, start: time, end: time.addingTimeInterval(60), value: steps))
            } else if minute < elapsed, minute + 1 - open > gap.count {
                gap = open ..< minute + 1
            }
        }
        if let total, !gap.isEmpty, total - sum >= gap.count {
            let from = start.addingTimeInterval(TimeInterval(gap.lowerBound * 60))
            let to = min(start.addingTimeInterval(TimeInterval(gap.upperBound * 60)), end)
            if to.timeIntervalSince(from) >= 1 { samples.append(.init(namespace: namespace, kind: .steps, start: from, end: to, value: total - sum)) }
        }
        return samples
    }

    /// The day's active calories: one sample a minute that has some. What the day's own total has
    /// beyond the minutes goes over the longest stretch without any record (without minutes, the
    /// whole day), where those minutes got lost; with a record for every minute there is no such
    /// place, and it is left out. Minutes that add up to more than the total stay as measured
    /// (docs/APPLE-HEALTH.md, section 1). `end`: when the total was read, or the day's end.
    static func activeEnergy(_ series: MinuteSeries?, total: Int?, start: Date, end: Date, namespace: UUID) -> [HealthExportSample] {
        let elapsed = min(max(Int((end.timeIntervalSince(start) / 60).rounded(.up)), 0), MinuteSeries.slots)
        var samples: [HealthExportSample] = []
        var sum = 0
        var gap = 0 ..< 0, open = 0
        for minute in 0 ..< MinuteSeries.slots {
            if let series, series.hasRecord(minute) {
                open = minute + 1
                guard let energy = series.kcal[minute], energy > 0 else { continue }
                sum += energy
                let time = start.addingTimeInterval(TimeInterval(minute * 60))
                samples.append(.init(namespace: namespace, kind: .activeEnergy, start: time, end: time.addingTimeInterval(60), value: energy))
            } else if minute < elapsed, minute + 1 - open > gap.count {
                gap = open ..< minute + 1
            }
        }
        if let total, total > sum, !gap.isEmpty {
            let from = start.addingTimeInterval(TimeInterval(gap.lowerBound * 60))
            let to = min(start.addingTimeInterval(TimeInterval(gap.upperBound * 60)), end)
            if to.timeIntervalSince(from) >= 1 {
                samples.append(.init(namespace: namespace, kind: .activeEnergy, start: from, end: to, value: total - sum))
            }
        }
        return samples
    }

    /// Heart rate and blood oxygen, one a minute.
    static func readings(_ series: MinuteSeries, namespace: UUID) -> [HealthExportSample] {
        var samples: [HealthExportSample] = []
        for index in 0 ..< MinuteSeries.slots {
            let time = series.time(ofMinute: index)
            if let heartRate = ValidRange.hr(series.heartRate[index]) {
                samples.append(.init(namespace: namespace, kind: .heartRate, start: time, end: time, value: heartRate))
            }
            if let oxygen = ValidRange.spo2(series.spo2[index]) {
                samples.append(.init(namespace: namespace, kind: .oxygen, start: time, end: time, value: oxygen))
            }
        }
        return samples
    }

    /// One sample a stage. A sleep the band gave no stages for (short ones) is one sample without one.
    static func sleep(_ segments: [StageSegment], bed: Date, wake: Date, namespace: UUID) -> [HealthExportSample] {
        guard bed < wake else { return [] }
        guard !segments.isEmpty else {
            return [.init(namespace: namespace, kind: .sleep, start: bed, end: wake, value: Int(StageKind.unknown.rawValue))]
        }
        var result: [HealthExportSample] = []
        for segment in segments {
            guard segment.minutes > 0, segment.start >= bed, segment.end <= wake,
                  segment.stage != .unknown, segment.stage != .notSleep else { continue }
            result.append(.init(namespace: namespace, kind: .sleep, start: segment.start,
                                end: segment.end, value: Int(segment.stage.rawValue)))
        }
        return result
    }

    /// SDNN in milliseconds, calculated from RR intervals rather than the nightly RMSSD.
    /// Require an independently placeable packet time; never invent a Health sample time.
    static func variability(_ segments: [RRSegment], bed: Date, wake: Date, namespace: UUID) -> [HealthExportSample] {
        guard bed < wake else { return [] }
        var samples: [HealthExportSample] = []
        for segment in segments {
            let candidates = [1.0, 1000.0, 1_000_000_000.0].map {
                Date(timeIntervalSince1970: Double(segment.tsRaw) / $0)
            }.filter { $0 >= bed && $0 < wake }
            guard candidates.count == 1, let start = candidates.first else { continue }
            var elapsed = 0.0, windowStart = 0.0
            var beats: [Int] = []
            func close() {
                let duration = elapsed - windowStart
                defer { windowStart = elapsed; beats = [] }
                let begin = start.addingTimeInterval(windowStart), end = start.addingTimeInterval(elapsed)
                guard duration >= HRV.minWindowSeconds, end <= wake, beats.count >= 2 else { return }
                var valid = Set<Int>()
                var pairs = 0
                for i in 1 ..< beats.count {
                    let a = beats[i - 1], b = beats[i]
                    guard HRV.rrRange.contains(a), HRV.rrRange.contains(b),
                          Double(abs(b - a)) <= HRV.maxJump * Double(a) else { continue }
                    pairs += 1; valid.insert(i - 1); valid.insert(i)
                }
                guard pairs >= HRV.minDifferences,
                      Double(pairs) >= HRV.minValidFraction * Double(beats.count - 1) else { return }
                let values = valid.sorted().map { Double(beats[$0]) }
                let mean = values.reduce(0, +) / Double(values.count)
                let variance = values.reduce(0.0) { $0 + pow($1 - mean, 2) } / Double(values.count)
                let sdnn = variance.squareRoot()
                guard sdnn.isFinite else { return }
                samples.append(.init(namespace: namespace, kind: .heartRateVariability,
                                     start: begin, end: end, value: Int(sdnn.rounded())))
            }
            for rr in segment.intervalsMs {
                beats.append(rr)
                elapsed += Double(min(max(rr, 0), HRV.rrRange.upperBound)) / 1000
                if elapsed - windowStart >= HRV.windowSeconds { close() }
            }
            close()
        }
        // Overlapping packets do not represent independent time windows.
        let sorted = samples.sorted { $0.start < $1.start }
        var nonoverlapping: [HealthExportSample] = []
        for sample in sorted {
            if let last = nonoverlapping.last, sample.start < last.end { continue }
            nonoverlapping.append(sample)
        }
        return nonoverlapping
    }
}
