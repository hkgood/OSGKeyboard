import CryptoKit
import Foundation
import OSGKeyboardShared
import SwiftUI

/// The host owns this state. Only term evidence and digests survive a pass.
struct HotwordLearning: Codable, Sendable {
    static let enabledKey = "hotwordLearning.enabled"
    static let stateKey = "hotwordLearning.progress.v1"
    static let lastKey = "hotwordLearning.last"
    static let blockedKey = "hotwordLearning.blocked"
    static let interval: TimeInterval = 7 * 86_400

    struct Observation: Codable, Sendable {
        let revision: Int64
        let digest: String
        let terms: [String]
        let date: Date
    }

    struct Candidate: Sendable {
        let term: String
        let origin: PersonalDictionary.Entry.LearningOrigin
        let count: Int
        let date: Date
    }

    var observations: [UUID: Observation] = [:]
    var pending = Set<UUID>()
    var last: Date?
    var processedTyping: [String: Date] = [:]

    static func key(_ term: String) -> String {
        term.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace }
    }

    // Only recover spelling from exact matches, never from phonetic aliases.
    private static let spellings: [String: String] = {
        var result = [String: String]()
        if let url = Bundle.main.url(forResource: "phrases", withExtension: "tsv"),
           let data = try? String(contentsOf: url, encoding: .utf8) {
            for line in data.split(separator: "\n").dropFirst() {
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count == 6, let weight = Int(fields[4]), weight >= 80 else { continue }
                let word = String(fields[0])
                let canonical = String(fields[5])
                guard fields[3] != "tech_term", fields[3] != "ai_term" else { continue }
                if word.count >= 2, word.allSatisfy({ !$0.isASCII && $0.isLetter }),
                   fields[2] == "ai_tech_seed", weight >= 85 {
                    result[key(word)] = word
                    continue
                }
                guard word.count >= 3, key(word) == key(canonical),
                      canonical.contains(where: \.isUppercase) else { continue }
                result[key(word)] = canonical
            }
        }
        return result
    }()

    private static let chineseNames = spellings.values.filter { $0.first?.isASCII == false }
        .sorted { $0.count > $1.count }

    static func canonical(_ word: String) -> String? {
        guard (2...40).contains(word.count), word.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            return nil
        }
        if let spelling = spellings[key(word)] { return spelling }
        // Mixed case is useful evidence even for previously unseen project names.
        guard word.range(of: #"[a-z][A-Z]"#, options: .regularExpression) != nil,
              word.filter(\.isNumber).count <= 3 else { return nil }
        return word
    }

    private static func observe(_ entry: SpeechHistoryEntry) -> Observation {
        let text = entry.text
        let normalized = text.lowercased().filter { $0.isLetter || $0.isNumber }
        let digest = Data(SHA256.hash(data: Data(normalized.utf8))).base64EncodedString()
        let words = text.split { !$0.isASCII || !($0.isLetter || $0.isNumber || "-_@./".contains($0)) }
        var terms = Set(words.compactMap { canonical(String($0).trimmingCharacters(in: CharacterSet(charactersIn: "."))) })
        for name in chineseNames where text.contains(name) && !terms.contains(where: { $0.contains(name) }) {
            terms.insert(name)
        }
        return Observation(revision: entry.revision, digest: digest, terms: Array(terms.sorted().prefix(32)), date: entry.createdAt)
    }

    mutating func collect(
        history: [SpeechHistoryEntry], typing: [FrequentTerm], now: Date
    ) -> [Candidate] {
        let eligible = history.filter { $0.source == .dictation && !$0.wasTranslation && !$0.text.isEmpty }
        let ids = Set(eligible.map(\.id))
        // Keep pending observations evicted by the 300-row history cap until the next pass.
        let oldest = history.map(\.createdAt).min() ?? now
        observations = observations.filter { id, evidence in
            ids.contains(id) || (history.count >= SyncedSpeechHistory.maxEntries && pending.contains(id) && evidence.date < oldest)
        }
        pending.formIntersection(observations.keys)
        for entry in eligible where observations[entry.id]?.revision != entry.revision {
            if observations[entry.id] == nil { pending.insert(entry.id) }
            observations[entry.id] = Self.observe(entry)
        }
        if pending.count > 600 {
            let overflow = pending.sorted { (observations[$0]?.date ?? .distantPast) > (observations[$1]?.date ?? .distantPast) }.dropFirst(600)
            for id in overflow {
                pending.remove(id)
                observations.removeValue(forKey: id)
            }
        }
        let due = last.map { now.timeIntervalSince($0) >= Self.interval && pending.count > 100 } ?? !pending.isEmpty
        var voice = [String: [String: Date]]()
        var spelling = [String: String]()
        for (id, observation) in observations where due || !pending.contains(id) {
            for term in observation.terms {
                let key = Self.key(term)
                voice[key, default: [:]][observation.digest] = max(
                    observation.date, voice[key]?[observation.digest] ?? .distantPast
                )
                spelling[key] = term
            }
        }
        var typed = [String: FrequentTerm]()
        var targets = due ? Set(voice.keys) : Set<String>()
        for item in typing {
            guard let term = Self.canonical(item.term) else { continue }
            let key = Self.key(term)
            typed[key] = item
            spelling[key] = term
            if item.lastSeenAt > (processedTyping[key] ?? .distantPast) { targets.insert(key) }
        }
        processedTyping = typed.mapValues(\.lastSeenAt)
        if due {
            last = now
            pending.removeAll()
            observations = observations.filter { ids.contains($0.key) }
        }
        return targets.sorted().compactMap { key in
            guard let term = spelling[key] else { return nil }
            let keyboard = typed[key]
            let hits = keyboard?.commitCount ?? 0
            let dates = Array(voice[key, default: [:]].values)
            let origin: PersonalDictionary.Entry.LearningOrigin
            if hits >= 2 && !dates.isEmpty {
                origin = .both
            } else if let keyboard, hits >= 3,
                      !Calendar.current.isDate(keyboard.firstSeenAt, inSameDayAs: keyboard.lastSeenAt) {
                origin = .typing
            } else if dates.count >= 3, Set(dates.map { Calendar.current.startOfDay(for: $0) }).count >= 2 {
                origin = .voice
            } else {
                return nil
            }
            return Candidate(term: term, origin: origin, count: hits + dates.count,
                             date: max(dates.max() ?? .distantPast, keyboard?.lastSeenAt ?? .distantPast))
        }
    }

    static func apply(_ candidates: [Candidate], blocked: Set<String>, to dictionary: inout PersonalDictionary) -> Int {
        var known = Set(dictionary.effectiveEntries.flatMap { [$0.term] + $0.aliases }.map(key))
        var budget = 200 - dictionary.entries.filter { $0.learningOrigin != nil }.count
        var changes = 0
        let ranked = candidates.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.term < $1.term
        }
        for item in ranked {
            let identifier = key(item.term)
            guard !blocked.contains(identifier), item.date > (dictionary.clearedAt ?? .distantPast) else { continue }
            if let index = dictionary.entries.firstIndex(where: { key($0.term) == identifier }) {
                var entry = dictionary.entries[index]
                guard item.date > (entry.lastUsedAt ?? .distantPast) else { continue }
                entry.lastUsedAt = item.date
                entry.usageCount = max(entry.usageCount, item.count)
                if entry.learningOrigin != nil, item.origin == .both { entry.learningOrigin = .both }
                dictionary.entries[index] = entry
            } else {
                guard budget > 0, known.insert(identifier).inserted else { continue }
                var entry = PersonalDictionary.Entry(term: item.term, category: PersonalDictionary.Entry.inferCategory(for: item.term),
                                                     source: .history, usageCount: item.count)
                entry.learningOrigin = item.origin
                entry.lastUsedAt = item.date
                dictionary.entries.append(entry)
                budget -= 1
            }
            changes += 1
        }
        if changes > 0 { dictionary.version += 1 }
        return changes
    }
}

extension Notification.Name {
    static let learnedHotwords = Notification.Name("learnedHotwords")
}

struct HotwordLearningModifier: ViewModifier {
    let flow: FlowSessionManager
    @Environment(\.scenePhase) private var phase
    @AppStorage(HotwordLearning.enabledKey) private var enabled = true
    @ObservedObject private var history = SpeechHistoryStore.shared

    func body(content: Content) -> some View {
        content.task(id: enabled && phase == .active ? history.entries.map { "\($0.id)-\($0.revision)" } : nil) {
            guard enabled, phase == .active, NSClassFromString("XCTestCase") == nil,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            repeat {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
            } while flow.shouldDeferHostHeavyWork
            let defaults = UserDefaults.standard
            let data = defaults.data(forKey: HotwordLearning.stateKey)
            let snapshot = history.entries
            let (state, candidates) = await Task.detached(priority: .utility) {
                var state = data.flatMap { try? JSONDecoder().decode(HotwordLearning.self, from: $0) } ?? HotwordLearning()
                let typing = FrequentTermStore().suggestions(
                    excludingPersonalTerms: [], limit: FrequentTermStore.maximumTrackedTerms
                )
                let candidates = state.collect(history: snapshot, typing: typing, now: Date())
                return (state, candidates)
            }.value
            guard !Task.isCancelled, enabled else { return }
            let blocked = Set(defaults.stringArray(forKey: HotwordLearning.blockedKey) ?? [])
            let mutation = candidates.isEmpty ? nil : AppGroupStore().updatePersonalDictionary { dictionary -> Int? in
                let changes = HotwordLearning.apply(candidates, blocked: blocked, to: &dictionary)
                return changes > 0 ? changes : nil
            }
            if let encoded = try? JSONEncoder().encode(state) {
                defaults.set(encoded, forKey: HotwordLearning.stateKey)
                defaults.set(state.last?.timeIntervalSince1970, forKey: HotwordLearning.lastKey)
            }
            if let mutation {
                NotificationCenter.default.post(name: .learnedHotwords, object: nil)
                try? await PersonalDictionaryCloudSync.shared.pushLocalIfEnabled(mutation.dictionary)
            }
        }
    }
}
