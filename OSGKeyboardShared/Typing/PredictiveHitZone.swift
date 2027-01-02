import Foundation

/// Partition the plane into side edges and row seams in raw touch coordinates.
/// A point belongs to at most one strip, even where three letters meet.
public struct PredictiveHitZone: Equatable, Sendable {
    public struct Strip: Equatable, Sendable {
        public let key: TypingKeyHitTarget
        public let donor: TypingKeyHitTarget
        public let rect: CGRect
        public var intrusion: CGRect { rect.intersection(donor.visualFrame) }
    }

    public let strips: [Strip]
    public let scores: [Character: CGFloat]
    private static let edgeDepth: CGFloat = 2

    public init?(layout: TypingKeyLayout, scores: [Character: CGFloat]) {
        guard !scores.isEmpty else { return nil }
        self.scores = scores
        var additions = [Strip]()
        let keys = layout.keys
        // Builder order is left to right, then top to bottom. Keep the
        // top/bottom edge bands free for competition across staggered rows.
        for (left, right) in zip(keys, keys.dropFirst()) {
            guard left.visualFrame.midY == right.visualFrame.midY,
                  let lhs = left.letter, let rhs = right.letter else { continue }
            let delta = scores[lhs, default: 0] - scores[rhs, default: 0]
            if let strip = Self.side(left, right, delta: delta) { additions.append(strip) }
        }

        let letters = keys.filter { $0.letter != nil }
        for (index, upper) in letters.enumerated() {
            let a = upper.visualFrame
            for lower in letters.dropFirst(index + 1) {
                let b = lower.visualFrame
                if b.minY > a.maxY + layout.verticalGap + 0.01 { break }
                guard b.minY >= a.maxY, a.minX < b.maxX, b.minX < a.maxX,
                      let top = upper.letter, let bottom = lower.letter else { continue }
                let delta = scores[top, default: 0] - scores[bottom, default: 0]
                if let strip = Self.seam(upper, lower, delta: delta, gap: layout.horizontalGap) {
                    additions.append(strip)
                }
            }
        }
        strips = additions
    }

    // Strong predictions can reach the cap edge without requiring a perfect score.
    private static func strength(_ delta: CGFloat) -> CGFloat {
        min(1, abs(delta) * 1.25)
    }

    private static func side(_ left: TypingKeyHitTarget, _ right: TypingKeyHitTarget, delta: CGFloat) -> Strip? {
        let a = left.visualFrame
        let b = right.visualFrame
        guard delta != 0, b.minX >= a.maxX else { return nil }
        let middle = (a.maxX + b.minX) / 2
        let width = ((b.minX - a.maxX) / 2 + edgeDepth) * strength(delta)
        let rect = CGRect(
            x: delta > 0 ? middle : middle - width, y: a.minY + edgeDepth,
            width: width, height: a.height - 2 * edgeDepth
        )
        return Strip(key: delta > 0 ? left : right, donor: delta > 0 ? right : left, rect: rect)
    }

    private static func seam(
        _ upper: TypingKeyHitTarget, _ lower: TypingKeyHitTarget, delta: CGFloat, gap: CGFloat
    ) -> Strip? {
        guard delta != 0 else { return nil }
        let a = upper.visualFrame
        let b = lower.visualFrame
        // Existing finger compensation moves the physical boundary down 4 pt.
        // Interpolate to the actual cap limit so the offset never stacks on it.
        let middle = (a.maxY + b.minY) / 2 + KeyHitTestingMetrics.intentOffsetY
        let limit = delta > 0 ? b.minY + edgeDepth : a.maxY - edgeDepth
        let height = (limit - middle) * strength(delta)
        guard (delta > 0 && height > 0) || (delta < 0 && height < 0) else { return nil }
        let start = max(a.minX, b.minX) - gap / 2
        let end = min(a.maxX, b.maxX) + gap / 2
        let rect = CGRect(x: start, y: middle + min(0, height), width: end - start, height: abs(height))
        return Strip(key: delta > 0 ? upper : lower, donor: delta > 0 ? lower : upper, rect: rect)
    }
}

extension TypingKeyHitTarget {
    var letter: Character? {
        guard behavior == .commitOnRelease, id.hasPrefix("grid."),
              label.count == 1, let char = label.lowercased().first,
              char.isASCII, char.isLetter || char == ";" else { return nil }
        return char
    }
}

extension TypingKeyLayout {
    public func hit(rawTouch point: CGPoint, zone: PredictiveHitZone?) -> TypingKeyHitTarget? {
        if let strip = zone?.strips.first(where: { $0.rect.contains(point) }),
           let current = key(id: strip.key.id), current.visualFrame == strip.key.visualFrame,
           current.letter == strip.key.letter {
            return current
        }
        return KeyHitTesting.hitTarget(
            rawTouch: point, targets: keys, keyPlaneBounds: keyPlaneBounds,
            horizontalGap: horizontalGap, verticalGap: verticalGap, hitWeights: hitWeights
        )
    }
}
