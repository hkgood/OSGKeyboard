import os
@testable import OSGKeyboardHostSupport
import OSGKeyboardShared
import XCTest

final class ApplePersonalHotwordTests: XCTestCase {
    private enum Failure: Error { case rejected }

    private func entry(_ term: String, usage: Int = 0) -> PersonalDictionary.Entry {
        .init(term: term, aliases: ["误识别"], category: .technical, source: .manual, usageCount: usage)
    }

    func testOnlyShortDistinctPersonalTermsAreIncluded() {
        XCTAssertEqual(PersonalDictionary().applePersonalHotwords(), [])
        let dictionary = PersonalDictionary(entries: [
            entry(" SwiftUI ", usage: 3), entry("swiftui"), entry("小明", usage: 1),
            entry(""), entry("A"), entry("123"), entry("a\nb"), entry(String(repeating: "a", count: 33))
        ])
        XCTAssertEqual(dictionary.applePersonalHotwords(), ["SwiftUI", "小明"])
    }

    func testCapAppliesAfterRankingAndFiltering() {
        var entries = (0...40).map { entry("term\($0)", usage: $0) }
        entries.append(entry("  ", usage: 100))
        let words = PersonalDictionary(entries: entries).applePersonalHotwords()
        XCTAssertEqual(words, (11...40).reversed().map { "term\($0)" })
    }

    func testChunkAndBatchShareSnapshotUntilReset() async throws {
        let source = OSAllocatedUnfairLock(initialState: ["小明"])
        let service = SpeechAnalyzerASR { source.withLock { $0 } }
        service.resetForNewUtterance()
        let chunk = try await service.withUtteranceHotwords { $0.joined() }
        source.withLock { $0 = ["小红"] }
        let batch = try await service.withUtteranceHotwords { $0.joined() }
        XCTAssertEqual(chunk, "小明")
        XCTAssertEqual(batch, chunk)
        service.resetForNewUtterance()
        let next = try await service.withUtteranceHotwords { $0.joined() }
        XCTAssertEqual(next, "小红")
        source.withLock { $0 = [] }
        service.resetForNewUtterance()
        let disabled = try await service.withUtteranceHotwords { $0.joined() }
        XCTAssertTrue(disabled.isEmpty)
    }

    func testRejectedContextRetriesOnceWithoutHints() async throws {
        let service = SpeechAnalyzerASR { ["SwiftUI"] }
        service.resetForNewUtterance()
        var attempts = [[String]]()
        let result = try await service.withUtteranceHotwords { phrases in
            attempts.append(phrases)
            if !phrases.isEmpty {
                throw SpeechAnalyzerASR.HintPreparationError(underlying: Failure.rejected)
            }
            return "baseline"
        }
        XCTAssertEqual(result, "baseline")
        XCTAssertEqual(attempts, [["SwiftUI"], []])
    }

    func testCancellationAndExplicitReplayNeverRetry() async throws {
        let service = SpeechAnalyzerASR { ["SwiftUI"] }
        service.resetForNewUtterance()
        var attempts = 0
        do {
            _ = try await service.withUtteranceHotwords { _ in
                attempts += 1
                throw SpeechAnalyzerASR.HintPreparationError(underlying: CancellationError())
            }
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        do {
            _ = try await service.withUtteranceHotwords(override: ["Replay"]) { phrases in
                attempts += 1
                XCTAssertEqual(phrases, ["Replay"])
                throw SpeechAnalyzerASR.HintPreparationError(underlying: Failure.rejected)
            }
            XCTFail("Expected rejection")
        } catch Failure.rejected {}
        XCTAssertEqual(attempts, 2)
    }
}
