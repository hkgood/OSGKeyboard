import Foundation

/// NXT2: sorted records with a layout byte, eight zero-padded prefix bytes
/// and 27 scores (a–z and semicolon). See Scripts/typing/build_next_letters.py.
enum NextLetterScores {
    private enum Layout: String {
        case english = "e"
        case microsoftOrSogou = "m"
        case full = "p"
        case xiaohe = "x"
    }

    private static let keys = Array("abcdefghijklmnopqrstuvwxyz;")
    private static let recordSize = 9 + keys.count
    private static let table: Data? = {
        guard let url = Bundle(for: EnglishLexicon.self).url(forResource: "next_letters", withExtension: "bin"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.starts(with: "NXT2".utf8), (data.count - 4).isMultiple(of: recordSize)
        else { return nil }
        return data
    }()

    static func lookup(_ prefix: String, language: TypingInputLanguage) -> [Character: CGFloat] {
        lookup(prefix, layout: language == .english ? .english : .full)
    }

    private static func lookup(_ prefix: String, layout: Layout) -> [Character: CGFloat] {
        guard !prefix.isEmpty, prefix.utf8.count <= 8, let table else { return [:] }
        var query = Array(layout.rawValue.utf8) + Array(prefix.utf8)
        query += Array(repeating: 0, count: 9 - query.count)
        var low = 0
        var high = (table.count - 4) / recordSize
        while low < high {
            let mid = (low + high) / 2
            let start = 4 + mid * recordSize
            let key = table[start..<(start + 9)]
            if key.elementsEqual(query) {
                var scores = [Character: CGFloat]()
                for index in keys.indices {
                    let value = table[start + 9 + index]
                    if value > 0 {
                        scores[keys[index]] = CGFloat(value) / 255
                    }
                }
                return scores
            }
            if key.lexicographicallyPrecedes(query) {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return [:]
    }

    static func pinyin(_ input: String, schema: TypingInputSchema) -> [Character: CGFloat] {
        switch schema {
        case .microsoftDoublePinyin, .sogouDoublePinyin:
            return doublePinyin(input, layout: .microsoftOrSogou)
        case .xiaoheDoublePinyin:
            return doublePinyin(input, layout: .xiaohe)
        case .fullPinyin:
            break
        }
        guard let legal = PinyinNextKeyResolver.validNextKeys(
            rawInput: input, schema: schema, language: .chinese, page: .letters
        ) else { return [:] }
        let normalized = input.lowercased().replacingOccurrences(of: "ü", with: "v")
        var segment = normalized.split(whereSeparator: { !$0.isLetter }).last.map(String.init) ?? ""
        // Back off at syllable boundaries when a long phrase has no entry.
        var scores = lookup(segment, language: .chinese)
        while scores.isEmpty && !segment.isEmpty {
            let syllable = PinyinSyllableTable.longestSyllablePrefix(of: segment)
            guard !syllable.isEmpty, syllable != segment else { break }
            segment.removeFirst(syllable.count)
            scores = lookup(segment, language: .chinese)
        }
        let fallback = scores.isEmpty ? 1 / sqrt(CGFloat(legal.count)) : 0.04
        return Dictionary(uniqueKeysWithValues: legal.map { ($0, scores[$0] ?? fallback) })
    }

    private static func doublePinyin(_ input: String, layout: Layout) -> [Character: CGFloat] {
        let segment = input.lowercased().split(
            omittingEmptySubsequences: false, whereSeparator: { $0 == "'" || $0 == " " }
        ).last ?? ""
        guard !segment.isEmpty, segment.allSatisfy({
            ($0.isASCII && $0.isLetter) || ($0 == ";" && layout == .microsoftOrSogou)
        }) else { return [:] }

        // Complete pair → next initial. Odd length → next final conditioned
        // on the preceding pair, falling back to the current initial alone.
        if segment.utf8.count.isMultiple(of: 2) {
            return lookup(String(segment.suffix(2)), layout: layout)
        }
        let scores = lookup(String(segment.suffix(3)), layout: layout)
        if scores.isEmpty && segment.count > 1 {
            return lookup(String(segment.suffix(1)), layout: layout)
        }
        return scores
    }
}

extension TypingSessionController {
    public var nextLetterScores: [Character: CGFloat] {
        guard suggestionsEnabled, page == .letters else { return [:] }
        if language == .english {
            return NextLetterScores.lookup(composition.preedit.lowercased(), language: .english)
        }
        // Raw keys take priority over separators inserted by Rime for display.
        // Only fall back to an uncommitted Latin spelling, never candidate text.
        var spelling = composition.rawInput
        if spelling.isEmpty {
            let display = composition.preedit
            let extra = schema == .fullPinyin ? " 'ü" : " ';"
            guard display.allSatisfy({ ($0.isASCII && $0.isLetter) || extra.contains($0) })
            else { return [:] }
            spelling = display.replacingOccurrences(of: " ", with: "")
        }
        return NextLetterScores.pinyin(spelling, schema: schema)
    }
}
