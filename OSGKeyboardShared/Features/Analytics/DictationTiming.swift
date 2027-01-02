import Foundation

/// The keyboard and host share a monotonic time base. Absolute marks stay
/// inside the App Group; only bounded intervals enter the analytics queue.
public struct DictationDeliveryMarks: Codable, Equatable, Sendable {
    let stopped: UInt64
    let inserted: UInt64
    let usedRaw: Bool

    public init(stopped: UInt64, inserted: UInt64 = DispatchTime.now().uptimeNanoseconds, usedRaw: Bool) {
        self.stopped = stopped
        self.inserted = inserted
        self.usedRaw = usedRaw
    }
}

public struct DictationProcessingMarks: Codable, Equatable, Sendable {
    public let mode: AnalyticsExecutionMode
    let recognized: UInt64
    let batchFallback: Bool
    var polishPath: DictationTiming.PolishPath
    var ready: UInt64?
    var usedRaw = false

    public init(
        mode: AnalyticsExecutionMode,
        recognized: UInt64 = DispatchTime.now().uptimeNanoseconds,
        batchFallback: Bool,
        polishPath: DictationTiming.PolishPath
    ) {
        self.mode = mode
        self.recognized = recognized
        self.batchFallback = batchFallback
        self.polishPath = polishPath
    }

    public func finished(
        at instant: UInt64 = DispatchTime.now().uptimeNanoseconds,
        path: DictationTiming.PolishPath? = nil,
        usedRaw: Bool = false
    ) -> Self {
        var result = self
        result.ready = instant
        result.usedRaw = usedRaw
        if let path { result.polishPath = path }
        return result
    }

    public func timing(for marks: DictationDeliveryMarks) -> DictationTiming? {
        // For rawReady watchdog recovery, the wait for polish ended at recovery.
        guard ready != nil || marks.usedRaw else { return nil }
        let end = ready ?? marks.inserted
        guard marks.stopped <= recognized, recognized <= end, end <= marks.inserted,
              marks.inserted - marks.stopped <= 120_000_000_000 else { return nil }
        // Round boundaries, not intervals, so the three stages sum exactly.
        let asr = Int((recognized - marks.stopped) / 1_000_000)
        let processed = Int((end - marks.stopped) / 1_000_000)
        let total = Int((marks.inserted - marks.stopped) / 1_000_000)
        return DictationTiming(
            stopToAsrMs: asr, polishMs: processed - asr, deliveryMs: total - processed,
            totalMs: total, batchFallback: batchFallback, polishPath: polishPath,
            delivery: usedRaw || marks.usedRaw ? .raw : .final
        )
    }
}

public struct DictationTiming: Codable, Equatable, Sendable {
    public enum PolishPath: String, Codable, Sendable {
        case off = "OFF"
        case skipped = "SKIPPED"
        case managed = "MANAGED"
        case byok = "BYOK"
        case local = "LOCAL"
    }

    public enum Delivery: String, Codable, Sendable {
        case final = "FINAL"
        case raw = "RAW"
    }

    public let stopToAsrMs: Int
    public let polishMs: Int
    public let deliveryMs: Int
    public let totalMs: Int
    public let batchFallback: Bool
    public let polishPath: PolishPath
    public let delivery: Delivery

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case stopToAsrMs, polishMs, deliveryMs, totalMs, batchFallback, polishPath, delivery
    }
}

extension DictationTiming {
    public init(from decoder: Decoder) throws {
        try AnalyticsCodableAllowlist.rejectUnknownKeys(
            in: decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue))
        )
        let values = try decoder.container(keyedBy: CodingKeys.self)
        stopToAsrMs = try values.decode(Int.self, forKey: .stopToAsrMs)
        polishMs = try values.decode(Int.self, forKey: .polishMs)
        deliveryMs = try values.decode(Int.self, forKey: .deliveryMs)
        totalMs = try values.decode(Int.self, forKey: .totalMs)
        batchFallback = try values.decode(Bool.self, forKey: .batchFallback)
        polishPath = try values.decode(PolishPath.self, forKey: .polishPath)
        delivery = try values.decode(Delivery.self, forKey: .delivery)
        guard [stopToAsrMs, polishMs, deliveryMs, totalMs].allSatisfy({ (0...120_000).contains($0) }),
              stopToAsrMs + polishMs + deliveryMs == totalMs else {
            throw AnalyticsModelError.invalidDimensions(.dictationTiming)
        }
    }
}
