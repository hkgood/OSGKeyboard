import Foundation

/// Local comparison only. Never attach matches or the normalized transcript to a violation.
struct PolishFactSignature {
    let numbers: [String]
    let negations: Int
    enum Commitment { case tentative, firm }
    let commitments: [Commitment]

    init(_ source: String) {
        let text = source.folding(options: .widthInsensitive, locale: nil)
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "−", with: "-")
        negations = Self.negative.matches(in: text, range: NSRange(text.startIndex..., in: text)).count
        commitments = Self.modal.matches(in: text, range: NSRange(text.startIndex..., in: text)).map {
            $0.range(at: 1).location != NSNotFound ? .tentative : .firm
        }
        numbers = Self.numericFacts(in: text)
    }

    // Ignore common discourse markers and non-negative compounds. Do not match "not" in "notice".
    private static let negative = try! NSRegularExpression(pattern:
        #"(?<!不得)不(?!得不|过|错|仅|但|如|妨|然|好意思|管|论)|没(?!问题|错)|未(?!来)|禁止|拒绝|无需|无法|勿|别(?=再|去|发|做|动|忘|把|给|用|说|删|付|提|改|急)"#
        + #"|(?<![a-z])(?:not(?! only)|no(?! problem)|never|cannot|without|[a-z]+n't)(?![a-z])"#)
    private static let modal = try! NSRegularExpression(pattern:
        #"(尽量|尽可能|争取|试着|尝试|可能|也许|或许|大概|预计|估计|应该|打算|计划|力争|(?<![a-z])(?:may(?!\s+\d)|might|maybe|perhaps|probably|possibly|should|try to|do my best|plan to|expect to)(?![a-z]))"#
        + #"|一定(?!程度|比例|数量|时间|范围)|肯定|保证|承诺|务必|必须|不得不|确保|必定|绝对|(?<![a-z])(?:must|definitely|certainly|guarantee|promise|ensure|for sure)(?![a-z])"#)
}

private extension PolishFactSignature {
    // Only parse spoken numerals with a quantity cue; 一下、一起、一定 are not quantities.
    static let spoken = try! NSRegularExpression(pattern:
        #"(?<=百分之)([零一二三四五六七八九十百]+(?:点[零一二三四五六七八九]+)?)"#
        + #"|(?<![零〇一二两三四五六七八九十百千万亿\d])(?!百分之|一点[儿点])([零〇一二两三四五六七八九十百千万亿]+)(?=\s*(?:[年月日号点时分秒元块个件次天周人份台本杯张条项套岁只公里折%]|美元|欧元|英镑))"#
        + #"|(?<![a-z])(zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(?=\s+(?:percent|dollars?|euros?|pounds?|hours?|minutes?|days?|weeks?|months?|years?|items?|people|tickets?|copies|[ap]\.?m)\b)"#)
    static let chinese: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.numberStyle = .spellOut
        return formatter
    }()
    static let english: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        return formatter
    }()

    static let weekdays = [
        "一": "monday", "二": "tuesday", "三": "wednesday", "四": "thursday",
        "五": "friday", "六": "saturday", "日": "sunday", "天": "sunday"
    ]
    static let relativeDates = [
        "今天": "today", "今日": "today", "昨天": "yesterday", "昨日": "yesterday",
        "明天": "tomorrow", "明日": "tomorrow", "后天": "后天", "前天": "前天"
    ]
    static let weekday = try! NSRegularExpression(pattern: #"(下下|上上|下|上|这|本)?(?:个)?(?:星期|礼拜|周)([一二三四五六日天])(?!次|个|天|遍)"#)
    static let weekOffsets = ["下下": "next next ", "上上": "last last ", "下": "next ",
                              "上": "last ", "这": "this ", "本": "this "]
    static let fraction = try! NSRegularExpression(pattern: #"([一二三四五六七八九十]+)分之([一二三四五六七八九十]+)"#)

    static func digits(in text: String) -> String {
        let result = NSMutableString(string: text)
        for match in weekday.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
            let day = result.substring(with: match.range(at: 2))
            let offset = match.range(at: 1)
            let prefix = offset.location == NSNotFound ? "" : weekOffsets[result.substring(with: offset)] ?? ""
            if let name = weekdays[day] {
                result.replaceCharacters(in: match.range, with: " \(prefix)\(name) ")
            }
        }
        for match in fraction.matches(in: result as String, range: NSRange(location: 0, length: result.length)).reversed() {
            if let denominator = chinese.number(from: result.substring(with: match.range(at: 1))),
               let numerator = chinese.number(from: result.substring(with: match.range(at: 2))) {
                result.replaceCharacters(in: match.range, with: "\(numerator)/\(denominator)")
            }
        }
        for match in spoken.matches(in: result as String, range: NSRange(location: 0, length: result.length)).reversed() {
            let value = result.substring(with: match.range)
            let formatter = match.range(at: 3).location == NSNotFound ? chinese : english
            let digits = value.compactMap(\.wholeNumberValue)
            if digits.count == value.count, digits.allSatisfy({ $0 < 10 }) {
                result.replaceCharacters(in: match.range, with: digits.map(String.init).joined())
            } else if let number = formatter.number(from: value) {
                result.replaceCharacters(in: match.range, with: number.stringValue)
            }
        }
        return result as String
    }

    // Match structured values before plain numbers. Preserve order and repetitions, so
    // a swapped price or the loss of one of two identical amounts is not overlooked.
    static let facts = try! NSRegularExpression(pattern:
        #"(?<![\d.])(?:(?<year>\d{4})\s*年\s*)?(?<month>\d{1,2})\s*月\s*(?<day>\d{1,2})\s*[日号]"#
        + #"|(?<![\d.])(?<yyyy>\d{4})[-/](?<mm>\d{1,2})[-/](?<dd>\d{1,2})(?!\d)"#
        + #"|(?<relative>今天|今日|昨天|昨日|明天|明日|前天|后天|(?<![a-z])(?:today|yesterday|tomorrow|(?:(?:next|this|last) ){0,2}(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday))(?![a-z]))"#
        + #"|(?:(?<period>上午|早上|凌晨|下午|晚上|中午)\s*)?(?<hour>\d{1,2})(?:(?:[:点时]\s*(?<minute>\d{1,2})分?|[点时](?<half>半|钟)?)(?:\s*(?<meridian>[ap]\.?m\.?)(?![a-z]))?|\s*(?<suffix>[ap]\.?m\.?)(?![a-z]))"#
        + #"|(?:v(?:ersion)?\s*|版本\s*)?(?<version>\d+(?:\.\d+){2,})"#
        + #"|(?:(?<sign>[+-])\s*)?(?:(?<prefix>人民币|美元|欧元|英镑|us\$|[$¥€£]|usd|cny|rmb|eur|gbp|百分之)\s*)?"#
        + #"(?<amount>[+-]?\d+(?:,\d{3})*(?:\.\d+)?)(?:\s*(?<scale>[万亿千]))?(?:\s*(?<unit>%|percent(?:age)?\b|美元|美金|欧元|英镑|元|块钱?|人民币|dollars?\b|euros?\b|pounds?\b|usd\b|cny\b|rmb\b|eur\b|gbp\b))?"#)

    static func numericFacts(in source: String) -> [String] {
        let text = digits(in: source) as NSString
        return facts.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map { match in
            func field(_ name: String) -> String {
                let range = match.range(withName: name)
                return range.location == NSNotFound ? "" : text.substring(with: range)
            }
            if let month = Int(field("month") + field("mm")), let day = Int(field("day") + field("dd")) {
                return "date:" + field("year") + field("yyyy") + "-\(month)-\(day)"
            }
            let relative = field("relative")
            if !relative.isEmpty { return relativeDates[relative] ?? relative }
            if var hour = Int(field("hour")) {
                let period = field("period") + field("meridian") + field("suffix")
                if period.hasPrefix("p") || ["下午", "晚上", "中午"].contains(period) {
                    if hour < 12 { hour += 12 }
                } else if !period.isEmpty, hour == 12 { hour = 0 }
                let minute = field("half") == "半" ? 30 : Int(field("minute")) ?? 0
                return "time:\(hour):\(minute)"
            }
            if !field("version").isEmpty { return "version:" + field("version") }
            let unit = field("prefix").isEmpty ? field("unit") : field("prefix")
            let amount = field("sign") + field("amount").replacingOccurrences(of: ",", with: "")
            let scale = field("scale")
            if !scale.isEmpty || !unit.isEmpty,
               amount.count < 38, let number = Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")) {
                let factor = ["千": 1_000, "万": 10_000, "亿": 100_000_000][scale] ?? 1
                return canonicalUnit(unit) + (number * Decimal(factor)).description
            }
            return amount + scale + unit
        }
    }

    static func canonicalUnit(_ value: String) -> String {
        switch value {
        case "美元", "美金", "us$", "$", "usd", "dollar", "dollars": return "usd"
        case "¥", "元", "块", "块钱", "人民币", "cny", "rmb": return "cny"
        case "€", "欧元", "eur", "euro", "euros": return "eur"
        case "£", "英镑", "gbp", "pound", "pounds": return "gbp"
        case "百分之", "%", "percent", "percentage": return "%"
        default: return value
        }
    }
}
