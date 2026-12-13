@testable import OSGKeyboard
import OSGKeyboardShared
import XCTest

final class HotwordLearningTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testFinalTextOnlyAndSchedule() throws {
        var state = HotwordLearning()
        var history = (0..<3).map { i in
            SpeechHistoryEntry(text: "第\(i)次用字节跳动和GitHub.", prePolishText: "MiniMax",
                               createdAt: now.addingTimeInterval(Double(-i * 86400)))
        }
        history.append(SpeechHistoryEntry(text: "第0次用字节跳动和GitHub."))
        let result = state.collect(history: history, typing: [], now: now)
        XCTAssertEqual(Set(result.map(\.term)), ["字节跳动", "GitHub"])
        XCTAssertTrue(result.allSatisfy { $0.count == 3 && $0.origin == .voice })
        state = try JSONDecoder().decode(HotwordLearning.self, from: JSONEncoder().encode(state))
        let next = now.addingTimeInterval(HotwordLearning.interval)
        history += (0..<100).map { SpeechHistoryEntry(text: "新记录\($0)", createdAt: now) }
        XCTAssertTrue(state.collect(history: history, typing: [], now: next).isEmpty)
        history.append(SpeechHistoryEntry(text: "新记录101", createdAt: now))
        XCTAssertTrue(state.collect(history: history, typing: [], now: next.addingTimeInterval(-1)).isEmpty)
        XCTAssertEqual(state.collect(history: history, typing: [], now: next).count, 2)
        XCTAssertEqual(state.last, next)
        XCTAssertTrue(state.pending.isEmpty)
    }

    func testTypingAndManualPrecedence() throws {
        var state = HotwordLearning()
        let typing = ["MiniMax", "GitHub", "Cursor"].map {
            FrequentTerm(term: $0, commitCount: 3, firstSeenAt: now.addingTimeInterval(-86400), lastSeenAt: now)
        }
        let candidates = state.collect(history: [.init(text: "使用MiniMax")], typing: typing, now: now)
        var dictionary = PersonalDictionary()
        dictionary.upsertManual(term: "Cursor")
        XCTAssertEqual(HotwordLearning.apply(candidates, blocked: ["github"], to: &dictionary), 2)
        XCTAssertEqual(dictionary.entries.count, 2)
        XCTAssertNil(dictionary.entries.first?.learningOrigin)
        XCTAssertEqual(dictionary.entries.last?.learningOrigin, .both)
        let ranked = dictionary.volcengineHotwords()
        XCTAssertLessThan(try XCTUnwrap(ranked.firstIndex(of: "Cursor")), try XCTUnwrap(ranked.firstIndex(of: "MiniMax")))
        XCTAssertEqual(HotwordLearning.apply(candidates, blocked: ["github"], to: &dictionary), 0)
        XCTAssertEqual(try JSONDecoder().decode(PersonalDictionary.self, from: JSONEncoder().encode(dictionary)), dictionary)
    }

    func testDuplicatesAndTranslationsExcluded() {
        var state = HotwordLearning()
        let history = (0..<5).flatMap { i in
            let day = now.addingTimeInterval(Double(-i * 86400))
            return [SpeechHistoryEntry(text: "重复MiniMax", createdAt: day),
                    SpeechHistoryEntry(text: "Cursor \(i)", wasTranslation: true, createdAt: day)]
        }
        XCTAssertTrue(state.collect(history: history, typing: [], now: now).isEmpty)
    }

    func testHeaderBudgetAndTierOrdering() throws {
        var dictionary = PersonalDictionary()
        for i in 0..<100 {
            var entry = PersonalDictionary.Entry(term: String(repeating: "词", count: 30) + String(i),
                                                 category: .properNoun, source: .history, usageCount: 500)
            entry.learningOrigin = .voice
            dictionary.entries.append(entry)
        }
        dictionary.upsertManual(term: "GitHub")
        let words = dictionary.volcengineHotwords()
        XCTAssertEqual(words.first, "GitHub")
        XCTAssertLessThan(words.count, 80)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(words).base64EncodedString().count, 4096)
    }

    func testLearningCannotReplaceManualEntryDuringMerge() {
        var manual = PersonalDictionary()
        manual.upsertManual(term: "GitHub")
        var learned = PersonalDictionary.Entry(term: "github", category: .productName, source: .history)
        learned.learningOrigin = .voice
        let other = PersonalDictionary(entries: [learned])
        for merged in [PersonalDictionary.merge(local: manual, remote: other),
                       PersonalDictionary.merge(local: other, remote: manual)] {
            XCTAssertEqual(merged.entries.map(\.term), ["GitHub"])
            XCTAssertNil(merged.entries.first?.learningOrigin)
        }
    }

    func testAliasAndClearedHistoryCannotRepopulateDictionary() {
        let existing = PersonalDictionary.Entry(term: "官方名称", aliases: ["Git Hub"],
                                                category: .productName, source: .manual)
        var dictionary = PersonalDictionary(entries: [existing])
        let candidates = [HotwordLearning.Candidate(term: "Git Hub", origin: .voice, count: 5, date: now)]
        XCTAssertEqual(HotwordLearning.apply(candidates, blocked: [], to: &dictionary), 0)
        dictionary.recordClearAll(at: now)
        XCTAssertEqual(HotwordLearning.apply(candidates, blocked: [], to: &dictionary), 0)
        XCTAssertTrue(dictionary.entries.isEmpty)
    }
}
