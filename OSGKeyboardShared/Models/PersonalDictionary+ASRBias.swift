// PersonalDictionary+ASRBias.swift
// OSGKeyboard · Shared
//
// Formats the user dictionary for cloud ASR bias (hotwords, Alibaba
// vocabulary entries, or Whisper-style prompt fragments).

import CryptoKit
import Foundation

public struct AlibabaHotwordEntry: Codable, Sendable, Equatable {
    public let text: String
    public let weight: Int
    public let lang: String?

    public init(text: String, weight: Int = 4, lang: String? = nil) {
        self.text = text
        self.weight = weight
        self.lang = lang
    }
}

extension PersonalDictionary {
    /// Stable fingerprint used to decide when to refresh Alibaba vocabulary.
    public func vocabularySyncFingerprint() -> String {
        let payload = effectiveEntries
            .sorted { $0.term.localizedCaseInsensitiveCompare($1.term) == .orderedAscending }
            .map { entry in
                let aliases = entry.aliases
                    .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                    .joined(separator: ",")
                return "\(entry.term.lowercased())|\(aliases)"
            }
            .joined(separator: ";")
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 智谱 `hotwords` — canonical terms only (aliases go to `asrPromptBias`).
    public func asrHotwords(maxCount: Int = 100) -> [String] {
        var seen = Set<String>()
        var words: [String] = []
        for entry in effectiveEntries {
            let term = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            let key = term.lowercased()
            guard seen.insert(key).inserted else { continue }
            words.append(term)
            if words.count >= maxCount { break }
        }
        return words
    }

    /// 阿里百炼热词表 — `text` + `weight` (+ optional `lang`).
    public func alibabaHotwordEntries(maxCount: Int = 500, defaultWeight: Int = 4) -> [AlibabaHotwordEntry] {
        var seen = Set<String>()
        var entries: [AlibabaHotwordEntry] = []
        for entry in effectiveEntries {
            let term = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, term.count <= 15 else { continue }
            let key = term.lowercased()
            guard seen.insert(key).inserted else { continue }
            entries.append(
                AlibabaHotwordEntry(
                    text: term,
                    weight: defaultWeight,
                    lang: Self.inferAlibabaLang(for: term)
                )
            )
            if entries.count >= maxCount { break }
        }
        return entries
    }

    /// Whisper / OpenAI-style short prompt bias (also used by MiMo text hint).
    public func asrPromptBias(maxCharacters: Int = 800) -> String {
        let entries = effectiveEntries
        guard !entries.isEmpty else { return "" }

        var lines: [String] = []
        for entry in entries {
            if entry.aliases.isEmpty {
                lines.append(entry.term)
            } else {
                let aliasHint = entry.aliases.prefix(4).joined(separator: ", ")
                lines.append("\(entry.term)（常见误识别：\(aliasHint)）")
            }
            let joined = lines.joined(separator: "；")
            if joined.count > maxCharacters {
                if lines.count == 1 {
                    return String(joined.prefix(maxCharacters))
                }
                lines.removeLast()
                break
            }
        }

        guard !lines.isEmpty else { return "" }
        let body = lines.joined(separator: "；")
        return "用户专有词汇，转写时请优先使用以下标准写法：\(body)"
    }

    /// Compact domain context for Alibaba Fun-ASR Flash `input_text`.
    public func alibabaContextText(maxCharacters: Int = 1200) -> String {
        let prompt = asrPromptBias(maxCharacters: maxCharacters)
        guard !prompt.isEmpty else { return "" }
        return prompt
    }

    private static func inferAlibabaLang(for term: String) -> String? {
        let hasNonASCII = term.unicodeScalars.contains { !$0.isASCII }
        if hasNonASCII { return "zh" }
        return "en"
    }

    /// Alias → canonical term pairs for deterministic post-ASR correction.
    /// Sorted longest-alias-first by the caller (`LocalASRTranscriptCorrector`).
    public func localCorrectionPairs() -> [LocalASRCorrectionPair] {
        var seen = Set<String>()
        var pairs: [LocalASRCorrectionPair] = []
        for entry in effectiveEntries {
            let term = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            for alias in entry.aliases {
                let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                guard trimmed.caseInsensitiveCompare(term) != .orderedSame else { continue }
                let key = "\(trimmed.lowercased())|\(term.lowercased())"
                guard seen.insert(key).inserted else { continue }
                pairs.append(LocalASRCorrectionPair(alias: trimmed, term: term))
            }
        }
        return pairs.sorted { lhs, rhs in
            if lhs.alias.count != rhs.alias.count {
                return lhs.alias.count > rhs.alias.count
            }
            return lhs.alias.localizedCaseInsensitiveCompare(rhs.alias) == .orderedAscending
        }
    }
}

extension PersonalDictionary.Entry {
    var hotwordPriority: Int {
        switch learningOrigin {
        case .both: return 85
        case .typing: return 75
        case .voice: return 65
        case nil:
            switch source {
            case .manual: return 100
            case .recentEdit: return 95
            case .history, .contacts: return 90
            }
        }
    }
}

extension PersonalDictionary {
    private static func rankedHotwordEntries(_ entries: [Entry]) -> [Entry] {
        entries.sorted {
            if $0.hotwordPriority != $1.hotwordPriority { return $0.hotwordPriority > $1.hotwordPriority }
            if $0.usageCount != $1.usageCount { return $0.usageCount > $1.usageCount }
            let left = $0.lastUsedAt ?? $0.createdAt
            let right = $1.lastUsedAt ?? $1.createdAt
            if left != right { return left > right }
            return $0.term < $1.term
        }
    }

    /// Match the local replay budget. Exclude built-ins and aliases (often misrecognitions).
    public func applePersonalHotwords() -> [String] {
        var words = [String]()
        var seen = Set<String>()
        for entry in Self.rankedHotwordEntries(entries) {
            let word = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard word.utf8.count <= 96, (2...32).contains(word.count),
                  word.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
                  word.rangeOfCharacter(from: .letters) != nil,
                  seen.insert(word.lowercased()).inserted else { continue }
            words.append(word)
            if words.count == 30 { break }
        }
        return words
    }

    /// One bounded, ordered list for the direct and gateway SAUC requests.
    public func volcengineHotwords() -> [String] {
        let ranked = Self.rankedHotwordEntries(effectiveEntries)
        var words = [String]()
        var seen = Set<String>()
        var bytes = 2
        for entry in ranked {
            let word = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, word.utf8.count <= 128,
                  word.rangeOfCharacter(from: .controlCharacters) == nil,
                  seen.insert(word.lowercased()).inserted,
                  let size = try? JSONEncoder().encode(word).count,
                  bytes + size + 1 <= 3072 else { continue }
            bytes += size + 1
            words.append(word)
            if words.count == 80 { break }
        }
        return words
    }
}
