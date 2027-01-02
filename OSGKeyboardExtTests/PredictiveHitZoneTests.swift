@testable import OSGKeyboardShared
import XCTest

final class PredictiveHitZoneTests: XCTestCase {
    private let layout = TypingKeyLayoutBuilder.build(
        size: CGSize(width: 374, height: 230),
        letterRows: StandardTypingLayout().rows(for: .letters, language: .english, shiftActive: true),
        pageSwitchLabel: "123", spaceLabel: "space", returnLabel: "return",
        keyWeight: { _, _, _ in 1 }
    )

    func testMultipleLettersGainAreaForGoAndQu() throws {
        for (prefix, expected) in [("go", "DAO"), ("qu", "EAIO")] {
            let scores = NextLetterScores.lookup(prefix, language: .english)
            let zone = try XCTUnwrap(PredictiveHitZone(layout: layout, scores: scores))
            let winners = Set(zone.strips.map(\.key.label))
            for letter in expected {
                XCTAssertTrue(winners.contains(String(letter)), "\(prefix) → \(letter)")
            }
            for strip in zone.strips {
                let point = CGPoint(x: strip.rect.midX, y: strip.rect.midY)
                XCTAssertEqual(layout.hit(rawTouch: point, zone: zone), strip.key)
                XCTAssertNotEqual(layout.hit(rawTouch: point, zone: nil), strip.key)
            }
        }
    }

    func testSharedGapUsesDifferenceAndEqualWeightsKeepMidpoint() throws {
        let equal = try XCTUnwrap(PredictiveHitZone(layout: layout, scores: ["f": 0.5, "g": 0.5]))
        XCTAssertEqual(equal.sides.count, 2)
        let unequal = try XCTUnwrap(PredictiveHitZone(layout: layout, scores: ["f": 0.5, "g": 0.75]))
        XCTAssertEqual(unequal.sides.count, 3)
        XCTAssertEqual(unequal.sides[1].rect.width, 1.5625, accuracy: 0.001)
        XCTAssertEqual(unequal.sides[1].key.label, "G")
    }

    func testPhraseFrequencyRanksLegalPinyinContinuations() {
        let scores = NextLetterScores.pinyin("zhongg", schema: .fullPinyin)
        XCTAssertEqual(Set(scores.keys), Set("aeou"))
        XCTAssertGreaterThan(scores["u", default: 0], scores["o", default: 0])
        XCTAssertTrue(NextLetterScores.pinyin("zhon'", schema: .fullPinyin).isEmpty)
        XCTAssertEqual(NextLetterScores.pinyin("ni'zh", schema: .fullPinyin),
                       NextLetterScores.pinyin("zh", schema: .fullPinyin))
    }

    func testDoublePinyinTracksPairsSeparatorsAndSchemaSpecificFinals() {
        for schema: TypingInputSchema in [.sogouDoublePinyin, .microsoftDoublePinyin, .xiaoheDoublePinyin] {
            let prefix = NextLetterScores.pinyin("nih", schema: schema)
            XCTAssertEqual(prefix.max { $0.value < $1.value }?.key, schema == .xiaoheDoublePinyin ? "c" : "k")
            XCTAssertEqual(NextLetterScores.pinyin("vsnih", schema: schema), prefix)
            XCTAssertEqual(NextLetterScores.pinyin("ni'h", schema: schema), NextLetterScores.pinyin("h", schema: schema))
            XCTAssertTrue(NextLetterScores.pinyin("ni'", schema: schema).isEmpty)
            XCTAssertFalse(NextLetterScores.pinyin("ni", schema: schema).isEmpty)
            XCTAssertEqual(NextLetterScores.pinyin("j", schema: schema)[";"] != nil, schema != .xiaoheDoublePinyin)
        }
        XCTAssertFalse(NextLetterScores.pinyin("j;", schema: .sogouDoublePinyin).isEmpty)
        XCTAssertTrue(NextLetterScores.pinyin("j;", schema: .xiaoheDoublePinyin).isEmpty)
    }

    func testSinglePredictionMovesSideAndRowEdgesButProtectsCenters() throws {
        let zone = try XCTUnwrap(PredictiveHitZone(layout: layout, scores: ["g": 1]))
        XCTAssertEqual(zone.sides.map(\.rect.width), [5, 5])
        for strip in zone.strips.map(\.rect) {
            let point = CGPoint(x: strip.midX, y: strip.midY)
            XCTAssertNotEqual(layout.hit(rawTouch: point, zone: nil)?.label, "G")
            XCTAssertEqual(layout.hit(rawTouch: point, zone: zone)?.label, "G")
        }
        for key in layout.keys {
            XCTAssertEqual(layout.hit(rawTouch: key.center, zone: zone)?.id, key.id)
        }
        let row = try XCTUnwrap(zone.strips.first).key.visualFrame
        for step in 0..<1500 {
            let point = CGPoint(x: CGFloat(step) / 4, y: row.midY)
            if !zone.strips.contains(where: { $0.rect.contains(point) }) {
                XCTAssertEqual(layout.hit(rawTouch: point, zone: zone), layout.hit(rawTouch: point, zone: nil))
            }
        }
    }

    func testGReachesBothStaggeredRowsAndOnlyTwoPointsOfEachCap() throws {
        let zone = try XCTUnwrap(PredictiveHitZone(layout: layout, scores: ["g": 1]))
        let donors = Set(zone.strips.map(\.donor.label))
        XCTAssertTrue(donors.isSuperset(of: ["F", "H", "T", "Y", "V"]))
        for strip in zone.strips {
            let edge = strip.intrusion
            XCTAssertFalse(edge.isEmpty)
            let side = strip.donor.center.y == strip.key.center.y
            XCTAssertLessThanOrEqual(side ? edge.width : edge.height, 2.001)
            let point = CGPoint(x: edge.midX, y: edge.midY)
            XCTAssertEqual(layout.hit(rawTouch: point, zone: nil), strip.donor)
            XCTAssertEqual(layout.hit(rawTouch: point, zone: zone), strip.key)
        }
    }

    func testDensePredictionsPartitionEdgesAndProtectKeyCores() throws {
        for width: CGFloat in [320, 430, 852] {
            let metrics = TypingSurfaceMetrics.metrics(
                isIPad: false, width: width, isExpandedPhone: false, isCompactHeightPhone: width > 500
            )
            let board = TypingKeyLayoutBuilder.build(
                size: CGSize(width: width - 16, height: 240),
                letterRows: StandardTypingLayout().rows(for: .letters, language: .english, shiftActive: false),
                pageSwitchLabel: "123", spaceLabel: "space", returnLabel: "return", metrics: metrics,
                keyWeight: { label, _, _ in label == "⇧" || label == "⌫" ? 1.35 : 1 }
            )
            let scores = Dictionary(uniqueKeysWithValues: "abcdefghijklmnopqrstuvwxyz".enumerated().map {
                ($0.element, CGFloat(($0.offset * 13) % 27) / 26)
            })
            let zone = try XCTUnwrap(PredictiveHitZone(layout: board, scores: scores))
            for (index, strip) in zone.strips.enumerated() {
                for other in zone.strips.dropFirst(index + 1) {
                    let overlap = strip.rect.intersection(other.rect)
                    XCTAssertTrue(overlap.isEmpty || min(overlap.width, overlap.height) < 0.001)
                }
                for key in board.keys {
                    let margin: CGFloat = key.letter == nil ? 0 : 2.01
                    let core = key.visualFrame.insetBy(dx: margin, dy: margin)
                    let overlap = strip.rect.intersection(core)
                    XCTAssertTrue(overlap.isEmpty)
                }
                let point = CGPoint(x: strip.rect.midX, y: strip.rect.midY)
                XCTAssertEqual(board.hit(rawTouch: point, zone: nil), strip.donor)
                XCTAssertEqual(board.hit(rawTouch: point, zone: zone), strip.key)
            }
        }
    }

    func testShiftDeleteAndOuterEdgesNeverDonateSpace() throws {
        for letter: Character in ["q", "p", "z", "m"] {
            let zone = try XCTUnwrap(PredictiveHitZone(layout: layout, scores: [letter: 1]))
            XCTAssertEqual(zone.sides.count, 1)
        }
        XCTAssertNil(PredictiveHitZone(layout: layout, scores: [:]))
    }

    func testTwoFingersRetainIndependentPredictionsAndCanSlide() throws {
        let tracker = TypingTouchTracker()
        let first = NSObject()
        let second = NSObject()
        let id = ObjectIdentifier(second)
        let zone = try XCTUnwrap(PredictiveHitZone(layout: layout, scores: ["g": 1]))
        let strip = try XCTUnwrap(zone.strips.first).rect
        let point = CGPoint(x: strip.midX, y: strip.midY)
        let down = tracker.began(id: ObjectIdentifier(first), at: point, layout: layout, zone: nil)
        XCTAssertEqual(down.playFeedback?.label, "F")
        let next = tracker.began(id: id, at: point, layout: layout, zone: zone)
        XCTAssertEqual(next.commits.map(\.label), ["F"])
        XCTAssertEqual(tracker.ended(id: id, at: point, layout: layout).commits.map(\.label), ["G"])
        _ = tracker.began(id: id, at: point, layout: layout, zone: zone)
        let other = try XCTUnwrap(layout.keys.first { $0.label == "H" })
        XCTAssertEqual(tracker.moved(id: id, at: other.center, layout: layout).playFeedback?.label, "H")
        XCTAssertTrue(tracker.cancelled(id: id).commits.isEmpty)
        _ = tracker.began(id: id, at: point, layout: layout, zone: nil)
        XCTAssertEqual(tracker.ended(id: id, at: point, layout: layout).commits.map(\.label), ["F"])
    }

    func testTrailingPinyinSeparatorClearsPrediction() {
        for input in ["zhon'", "zhon "] {
            XCTAssertNil(PinyinNextKeyResolver.validNextKeys(
                rawInput: input, schema: .fullPinyin, language: .chinese, page: .letters
            ))
        }
    }
}

private extension PredictiveHitZone {
    var sides: [Strip] { strips.filter { $0.key.center.y == $0.donor.center.y } }
}
