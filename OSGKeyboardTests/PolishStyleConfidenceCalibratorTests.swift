// PolishStyleConfidenceCalibratorTests.swift
// OSGKeyboard · Tests
//
// Verifies personal-style confidence accumulates across relearns, and that the
// "new evidence" window neither skips edited rows nor drops a backlog.

@testable import OSGKeyboardShared
import XCTest

final class PolishStyleConfidenceCalibratorTests: XCTestCase {
    // MARK: - Calibrator

    func testIncrementalRoundRaisesConfidenceAboveFlatModelReport() {
        // The model reports a flat 0.4 for a small slice; the prior was 0.4.
        let result = PolishStyleConfidenceCalibrator.calibrate(
            Self.evidence(confidence: 0.4),
            prior: Self.prior(confidence: 0.4),
            newEvidence: Self.newEvidence(characters: 500)
        )

        XCTAssertGreaterThan(result.confidence, 0.4)
    }

    func testConfidenceNeverFallsBelowPriorWithoutContradiction() {
        let result = PolishStyleConfidenceCalibrator.calibrate(
            Self.evidence(confidence: 0.45),
            prior: Self.prior(confidence: 0.6),
            newEvidence: Self.newEvidence(characters: 500)
        )

        XCTAssertGreaterThanOrEqual(result.confidence, 0.6)
    }

    func testRepeatedRoundsKeepClimbingAndCrossSufficiency() {
        var anchor = 0.3
        var status = PolishStyleLearningEvidence.Status.insufficient
        for _ in 0..<6 {
            let result = PolishStyleConfidenceCalibrator.calibrate(
                // The model stays conservative: never above, slightly below
                // the previous overall confidence it was shown.
                Self.evidence(confidence: max(0.3, anchor - 0.05)),
                prior: Self.prior(confidence: anchor),
                newEvidence: Self.newEvidence(characters: 600)
            )
            XCTAssertGreaterThan(result.confidence, anchor)
            anchor = result.confidence
            status = result.status
        }

        XCTAssertGreaterThanOrEqual(anchor, 0.5)
        XCTAssertEqual(status, .sufficient)
    }

    func testNewContradictionWithholdsTheFloor() {
        let contradicted = Self.evidence(
            confidence: 0.3,
            contradictions: [.init(trait: "简短直接", summary: "新样本改用长句")]
        )

        let result = PolishStyleConfidenceCalibrator.calibrate(
            contradicted,
            prior: Self.prior(confidence: 0.6),
            newEvidence: Self.newEvidence(characters: 2_000)
        )

        XCTAssertEqual(result.confidence, 0.3)
    }

    func testLargeUnexplainedDropIsHonoured() {
        let result = PolishStyleConfidenceCalibrator.calibrate(
            Self.evidence(confidence: 0.2),
            prior: Self.prior(confidence: 0.7),
            newEvidence: Self.newEvidence(characters: 2_000)
        )

        XCTAssertEqual(result.confidence, 0.2)
    }

    func testModelConfidenceAboveTheFloorIsKept() {
        let result = PolishStyleConfidenceCalibrator.calibrate(
            Self.evidence(confidence: 0.9),
            prior: Self.prior(confidence: 0.5),
            newEvidence: Self.newEvidence(characters: 500)
        )

        XCTAssertEqual(result.confidence, 0.9)
    }

    func testFullRunAndLegacyPriorAreUntouched() {
        let evidence = Self.evidence(confidence: 0.3)

        XCTAssertEqual(
            PolishStyleConfidenceCalibrator.calibrate(
                evidence,
                prior: nil,
                newEvidence: Self.newEvidence(characters: 2_500)
            ).confidence,
            0.3
        )
        XCTAssertEqual(
            PolishStyleConfidenceCalibrator.calibrate(
                evidence,
                prior: Self.prior(confidence: nil),
                newEvidence: Self.newEvidence(characters: 2_500)
            ).confidence,
            0.3
        )
    }

    func testAccumulatedConfidenceStaysBelowCertainty() {
        let result = PolishStyleConfidenceCalibrator.calibrate(
            Self.evidence(confidence: 0.9),
            prior: Self.prior(confidence: 0.94),
            newEvidence: Self.newEvidence(characters: 50_000)
        )

        XCTAssertLessThanOrEqual(
            result.confidence,
            PolishStyleConfidenceCalibrator.accumulatedConfidenceCeiling
        )
    }

    func testUserEditsOutweighPlainCharacters() {
        let plain = PolishStyleConfidenceCalibrator.NewEvidence(
            asrEffectiveCharacterCount: 500,
            asrUserEditedExampleCount: 0,
            replyExampleCount: 0,
            replyFinalEditCount: 0
        )
        let edited = PolishStyleConfidenceCalibrator.NewEvidence(
            asrEffectiveCharacterCount: 500,
            asrUserEditedExampleCount: 3,
            replyExampleCount: 0,
            replyFinalEditCount: 0
        )

        XCTAssertGreaterThan(edited.weightedAmount, plain.weightedAmount)
    }

    // MARK: - New-evidence window

    func testEditedOldExampleCountsAsNewAfterLearnedThrough() {
        let learnedThrough = Date(timeIntervalSince1970: 2_000)
        let edited = PolishStyleLearningExample(
            prePolishText: String(repeating: "旧", count: 600),
            finalText: "改后",
            polishStyleID: nil,
            wasUserEdited: true,
            createdAt: Date(timeIntervalSince1970: 1_000),
            modifiedAt: Date(timeIntervalSince1970: 3_000)
        )
        let untouched = PolishStyleLearningExample(
            prePolishText: String(repeating: "旧", count: 600),
            finalText: "原样",
            polishStyleID: nil,
            createdAt: Date(timeIntervalSince1970: 1_500)
        )
        let corpus = PolishStyleLearningCorpus(
            examples: [edited, untouched],
            effectiveCharacterCount: 1_200
        )

        let newer = corpus.examples(after: learnedThrough)

        XCTAssertEqual(newer.examples.map(\.finalText), ["改后"])
        XCTAssertEqual(newer.effectiveCharacterCount, 600)
    }

    func testCatchUpWindowTakesOldestFirstAndResumesAfterItsCutoff() {
        // 25 × 1,000 characters against a 20,000-character learning window.
        let examples = Self.thousandCharacterExamples(count: 25)

        let window = PolishStyleLearningService.selectLearningWindow(
            asr: examples,
            reply: [],
            incremental: true
        )

        XCTAssertEqual(window.asr.count, 20)
        XCTAssertEqual(window.asr.first?.finalText, "第1条")
        XCTAssertEqual(window.asr.last?.finalText, "第20条")
        XCTAssertEqual(window.cutoff, Date(timeIntervalSince1970: 2_000))
    }

    func testCatchUpWindowStopsAtTheEarlierDomainCutoff() {
        // The reply backlog (13 > 12) truncates earlier than dictation, so the
        // dictation past that point must wait for the next round too.
        let examples = Self.thousandCharacterExamples(count: 20)
        let replies = (1...13).map { index in
            PolishStyleReplyLearningExample(
                receivedMessage: "m\(index)",
                ordinaryCandidate: "o\(index)",
                selection: .ordinary,
                createdAt: Date(timeIntervalSince1970: Double(index) * 100 + 50)
            )
        }

        let window = PolishStyleLearningService.selectLearningWindow(
            asr: examples,
            reply: replies,
            incremental: true
        )

        XCTAssertEqual(window.reply.count, 12)
        XCTAssertEqual(window.cutoff, Date(timeIntervalSince1970: 1_250))
        XCTAssertEqual(window.asr.count, 12)
    }

    func testCatchUpWindowHasNoCutoffWhenEverythingFits() {
        let example = PolishStyleLearningExample(
            prePolishText: String(repeating: "字", count: 600),
            finalText: "唯一",
            polishStyleID: nil,
            createdAt: Date(timeIntervalSince1970: 100)
        )

        let window = PolishStyleLearningService.selectLearningWindow(
            asr: [example],
            reply: [],
            incremental: true
        )

        XCTAssertEqual(window.asr.count, 1)
        XCTAssertNil(window.cutoff)
    }

    func testFullWindowKeepsTheNewest20000Characters() {
        let examples = Self.thousandCharacterExamples(count: 25)

        let window = PolishStyleLearningService.selectLearningWindow(
            asr: examples,
            reply: [],
            incremental: false
        )

        XCTAssertEqual(window.asr.count, 20)
        XCTAssertEqual(window.asr.first?.finalText, "第6条")
        XCTAssertEqual(window.asr.last?.finalText, "第25条")
        XCTAssertNil(window.cutoff)
    }

    func testFullWindowUsesEverythingBetweenTheGateAndTheCap() {
        let examples = Self.thousandCharacterExamples(count: 8)

        let window = PolishStyleLearningService.selectLearningWindow(
            asr: examples,
            reply: [],
            incremental: false
        )

        XCTAssertEqual(window.asr.count, 8)
    }

    // MARK: - Evidence chunks

    func testChunksSplitAtFiveThousandEffectiveCharactersChronologically() {
        let chunks = PolishStyleLearningService.evidenceChunks(
            from: Self.thousandCharacterExamples(count: 12)
        )

        XCTAssertEqual(chunks.map(\.count), [5, 5, 2])
        XCTAssertEqual(chunks[0].first?.finalText, "第1条")
        XCTAssertEqual(chunks[2].last?.finalText, "第12条")
    }

    func testChunksSplitEarlyWhenShortEntriesInflateThePayload() {
        // 100 characters each, but 400 characters of before+after per entry.
        let examples = (1...50).map { index in
            PolishStyleLearningExample(
                prePolishText: String(repeating: "短", count: 100),
                finalText: String(repeating: "后", count: 300),
                polishStyleID: nil,
                createdAt: Date(timeIntervalSince1970: Double(index))
            )
        }

        let chunks = PolishStyleLearningService.evidenceChunks(from: examples)

        // 14,000 / 400 = 35 per chunk, well before the 5,000-character cap.
        XCTAssertEqual(chunks.map(\.count), [35, 15])
    }

    func testEmptyWindowStillYieldsOneChunkForReplyOnlyLearning() {
        XCTAssertEqual(PolishStyleLearningService.evidenceChunks(from: []).count, 1)
    }

    // MARK: - Fixtures

    private static func thousandCharacterExamples(
        count: Int
    ) -> [PolishStyleLearningExample] {
        (1...count).map { index in
            PolishStyleLearningExample(
                prePolishText: String(repeating: "字", count: 1_000),
                finalText: "第\(index)条",
                polishStyleID: nil,
                createdAt: Date(timeIntervalSince1970: Double(index) * 100)
            )
        }
    }

    private static func newEvidence(
        characters: Int
    ) -> PolishStyleConfidenceCalibrator.NewEvidence {
        PolishStyleConfidenceCalibrator.NewEvidence(
            asrEffectiveCharacterCount: characters,
            asrUserEditedExampleCount: 0,
            replyExampleCount: 0,
            replyFinalEditCount: 0
        )
    }

    private static func evidence(
        confidence: Double,
        contradictions: [PolishStyleLearningEvidence.Contradiction] = []
    ) -> PolishStyleLearningEvidence {
        let trait = PolishStyleLearningEvidence.Trait(
            name: "简短直接",
            description: "反复使用短句",
            confidence: min(confidence, 0.35),
            supportCount: 3
        )
        return PolishStyleLearningEvidence(
            status: confidence >= 0.5 ? .sufficient : .insufficient,
            confidence: confidence,
            asr: .init(traits: [trait], evidence: [], contradictions: contradictions),
            reply: .init(traits: [], evidence: [], contradictions: [])
        )
    }

    private static func prior(
        confidence: Double?
    ) -> PolishStyleLearningPriorEvidence {
        PolishStyleLearningPriorEvidence(
            asr: .init(traits: [], contradictions: []),
            reply: .init(traits: [], contradictions: []),
            learnedThrough: Date(timeIntervalSince1970: 0),
            cumulativeASRExampleCount: 5,
            cumulativeASREffectiveCharacterCount: 2_500,
            cumulativeReplyExampleCount: 0,
            cumulativeReplyFinalEditCount: 0,
            confidence: confidence
        )
    }
}
