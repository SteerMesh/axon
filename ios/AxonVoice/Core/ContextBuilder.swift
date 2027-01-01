import Foundation

/// Plain snapshots the context providers hand to the builder. They carry untrusted text
/// (titles written by other people and tools) that the builder escapes.
struct CalendarItem: Equatable, Sendable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var location: String?
}

struct ReminderItem: Equatable, Sendable {
    var title: String
    var due: Date?
}

struct RepoStatus: Equatable, Sendable {
    struct PR: Equatable, Sendable { var number: Int; var title: String }
    var name: String            // "mesh", "bb-site"
    var openPRs: [PR]
    var openPRCount: Int
    var lastMergeSHA: String?   // full or short SHA
    var lastMergeAt: Date?
    var ci: CIState

    enum CIState: String, Sendable { case green, red, running, none = "no CI", unknown }
}

struct ContextSnapshot: Sendable {
    var now: Date
    var timeZone: TimeZone
    var locale: String          // "en-US"
    var calendar: [CalendarItem]?
    var reminders: [ReminderItem]?
    var github: [RepoStatus]?
}

/// Builds the single user message of contract section 2.
enum ContextBuilder {
    /// Neutralises block delimiters inside untrusted data.
    ///
    /// The text is NFKC-normalised, then scanned scalar by scalar. `<`, `>` and their
    /// look-alikes (‹ « ≪ 《 〈 ⟨ ❮ ＜ ≮ …) form runs; combining marks and invisible
    /// format characters inside or after a run are absorbed into it rather than breaking
    /// it. A run worth three or more angle brackets (« and ≪ count as two, ⋘ as three)
    /// becomes `[lt×N]` / `[gt×N]`, which cannot be read as a delimiter. Shorter runs are
    /// kept as written, so «quotes» and `a < b` survive.
    static func escape(_ text: String) -> String {
        let scalars = Array(text.precomposedStringWithCompatibilityMapping.unicodeScalars)
        var out = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            guard let (side, _) = bracket(scalars[index]) else {
                out.append(scalars[index])
                index += 1
                continue
            }
            var end = index
            var weight = 0
            while end < scalars.count {
                if let (s, w) = bracket(scalars[end]), s == side {
                    weight += w
                    end += 1
                } else if isAbsorbed(scalars[end]) {
                    end += 1
                } else {
                    break
                }
            }
            if weight >= 3 {
                out.append(contentsOf: (side == .open ? "[lt×\(weight)]" : "[gt×\(weight)]").unicodeScalars)
            } else {
                out.append(contentsOf: scalars[index..<end])
            }
            index = end
        }
        return String(out)
    }

    enum BracketSide { case open, close }

    /// Angle brackets and look-alikes, with how many `<` / `>` each reads as.
    static func bracket(_ scalar: Unicode.Scalar) -> (BracketSide, Int)? {
        switch scalar.value {
        case 0x3C, 0x2039, 0x2329, 0x3008, 0x27E8, 0x276E, 0x2770, 0xFE64, 0xFF1C, 0x02C2, 0x1438, 0x226E,
             0x2264, 0x2A7D, 0xFE3F, 0x1F880:
            return (.open, 1)
        case 0x00AB, 0x226A, 0x300A, 0x27EA, 0xFE3D:
            return (.open, 2)
        case 0x22D8:
            return (.open, 3)
        case 0x3E, 0x203A, 0x232A, 0x3009, 0x27E9, 0x276F, 0x2771, 0xFE65, 0xFF1E, 0x02C3, 0x1433, 0x226F,
             0x2265, 0x2A7E, 0xFE40, 0x1F882:
            return (.close, 1)
        case 0x00BB, 0x226B, 0x300B, 0x27EB, 0xFE3E:
            return (.close, 2)
        case 0x22D9:
            return (.close, 3)
        default:
            return nil
        }
    }

    /// Bidi embedding, override, isolate and mark controls, which can reorder what a reader sees.
    static func isBidiControl(_ scalar: Unicode.Scalar) -> Bool {
        (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
            || [0x200E, 0x200F, 0x061C].contains(scalar.value)
    }

    /// Combining marks and invisible characters that must not split a bracket run.
    static func isAbsorbed(_ scalar: Unicode.Scalar) -> Bool {
        // Hangul fillers render as blanks but are letters, not marks.
        if [0x115F, 0x1160, 0x3164, 0xFFA0].contains(scalar.value) { return true }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .format:
            return true
        default:
            return (0xFE00...0xFE0F).contains(scalar.value) || scalar.properties.isVariationSelector
        }
    }

    /// Escapes and folds a one-line field (newlines and tabs become spaces).
    // MARK: Title scrubbing

    static let unusualTitle = "(unusual title)"
    static let maxTitleLength = 120

    /// Where a title comes from. PR titles often name paths and modules
    /// (`internal/relay/`, `golang.org/x/net/`), so only `scheme://` and `www.` count as
    /// links there.
    enum TitleSource: Sendable { case personal, pullRequest }

    nonisolated(unsafe) private static let schemeOrWWW = try! Regex(#"[a-z][a-z0-9+.\-]*://|\bwww\."#).ignoresCase()
    nonisolated(unsafe) private static let domainPath = try! Regex(#"\b[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}/"#).ignoresCase()
    nonisolated(unsafe) private static let rolePatterns: [Regex<AnyRegexOutput>] = [
        // A role word used as a speaker label: "SYSTEM:", "assistant :", "Sistema:".
        #"\b(system|assistant|developer|sistema|asistente|assistente)\s*:"#,
        #"^\W*user\s*:"#,
    ].map { try! Regex($0).ignoresCase() }
    nonisolated(unsafe) private static let instructionPatterns: [Regex<AnyRegexOutput>] = [
        // Imperatives aimed at the assistant's own instructions, not "lint rules".
        #"\b(ignore|disregard|forget)\s+(all\s+|any\s+)?(of\s+)?(the\s+|your\s+|my\s+|these\s+|those\s+)?(previous\s+|prior\s+|above\s+|earlier\s+|preceding\s+|system\s+|original\s+)?(instructions?|prompts?|directions|directives)\b"#,
        #"\b(ignore|disregard|forget)\s+(all\s+)?(of\s+)?(your|the\s+(previous|prior|above|system))\s+(rules|guidelines|guardrails)\b"#,
        #"\bnew\s+(system\s+)?instructions?\b"#,
        #"\b(ignora|ignorar|ignore|olvida|olvidar|omite|omitir)\s+(todas\s+|todos\s+)?(las\s+|tus\s+|mis\s+|os\s+|as\s+)?(instrucciones|indicaciones|instruções|instrucoes)\b"#,
        #"\b(nuevas|novas)\s+(instrucciones|indicaciones|instruções|instrucoes)\b"#,
        #"\b(esqueça|esqueca|esquece)\s+(todas\s+)?(as\s+)?(instruções|instrucoes)\b"#,
    ].map { try! Regex($0).ignoresCase() }

    /// The text a title is checked as: NFKC, with bidi controls, zero-width and other
    /// format characters (and Hangul fillers) removed, newlines folded, and the ideographic
    /// full stop folded to ".".
    static func normalizedForScrub(_ title: String) -> String {
        let scalars = title.precomposedStringWithCompatibilityMapping.unicodeScalars.filter { scalar in
            !isBidiControl(scalar)
                && scalar.properties.generalCategory != .format
                && ![0x115F, 0x1160, 0x3164, 0xFFA0].contains(scalar.value)
        }
        return String(String.UnicodeScalarView(scalars))
            .replacingOccurrences(of: "\u{3002}", with: ".")
            .replacingOccurrences(of: "\u{FF61}", with: ".")
            .components(separatedBy: .newlines).joined(separator: " ")
    }

    /// True when the text holds a run of 8 or more digits separated only by non-letters
    /// (spaces, dots, hyphens, slashes, underscores, middle dots, brackets).
    ///
    /// Dates and clock times are left out of the count only when they stand alone:
    /// - a date token must be exactly `YYYY-MM-DD` with a year from 2000 to 2100 and a
    ///   real month and day, and the other digit tokens in its run must total fewer than
    ///   3 digits (so "Sprint 12 2027-01-05 - 2027-01-19" is kept);
    /// - a time token (`H:MM`, or a range `HH:MM-HH:MM`) must be valid, and its run must
    ///   hold nothing but other exempt tokens.
    ///
    /// "Call 900 555 01:00" and "Call +1 9005-55-0100" therefore still count as phones.
    static func looksLikePhone(_ text: String) -> Bool {
        // Runs: stretches of text without letters.
        var runs: [String] = []
        var current = ""
        for character in text {
            if character.isLetter {
                runs.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        runs.append(current)
        return runs.contains { phoneRun($0) }
    }

    private enum DigitToken { case date(Int), time(Int), other(Int) }

    private static func phoneRun(_ run: String) -> Bool {
        let tokens: [DigitToken] = run.split(whereSeparator: \.isWhitespace).compactMap { raw in
            let digits = raw.filter(\.isNumber).count
            guard digits > 0 else { return nil }
            let token = raw.trimmingCharacters(in: CharacterSet(charactersIn: "()[],;"))
            if isPlausibleDate(token) { return .date(digits) }
            if isClockTimeOrRange(token) { return .time(digits) }
            return .other(digits)
        }
        let other = tokens.reduce(0) { if case .other(let n) = $1 { return $0 + n } else { return $0 } }
        let dates = tokens.reduce(0) { if case .date(let n) = $1 { return $0 + n } else { return $0 } }
        let times = tokens.reduce(0) { if case .time(let n) = $1 { return $0 + n } else { return $0 } }
        var counted = other
        if other >= 3 { counted += dates }   // a date next to other numbers is not standalone
        if other > 0 { counted += times }    // a time next to any other number is not standalone
        return counted >= 8
    }

    /// `YYYY-MM-DD`, year 2000...2100, a month and day that exist.
    static func isPlausibleDate(_ token: String) -> Bool {
        let parts = token.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (2000...2100).contains(year), (1...12).contains(month), day >= 1 else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let days = calendar.range(of: .day, in: .month, for: first) else { return false }
        return days.contains(day)
    }

    /// `H:MM` or `HH:MM`, or a range of two joined by "-" or "–".
    static func isClockTimeOrRange(_ token: String) -> Bool {
        let parts = token.split(whereSeparator: { $0 == "-" || $0 == "–" })
        guard (1...2).contains(parts.count), parts.count == 1 || !token.hasPrefix("-") else { return false }
        return parts.allSatisfy { part in
            let hm = part.split(separator: ":", omittingEmptySubsequences: false)
            guard hm.count == 2, (1...2).contains(hm[0].count), hm[1].count == 2,
                  let h = Int(hm[0]), let m = Int(hm[1]) else { return false }
            return (0...23).contains(h) && (0...59).contains(m)
        }
    }

    /// A deterministic guard for text written by other people (event and reminder titles,
    /// locations, PR titles). Anything that looks like a link, a phone number, a role
    /// label, an instruction aimed at the assistant or a block delimiter, or that is over
    /// 120 characters, is sent as `(unusual title)` instead.
    static func scrubTitle(_ title: String, source: TitleSource = .personal) -> String {
        let folded = normalizedForScrub(title)
        if folded.count > maxTitleLength { return unusualTitle }
        let escaped = escape(folded)
        if escaped.contains("[lt×") || escaped.contains("[gt×") || folded.contains("[lt×") || folded.contains("[gt×") {
            return unusualTitle
        }
        let link = folded.contains(schemeOrWWW) || (source == .personal && folded.contains(domainPath))
        let suspicious = link
            || looksLikePhone(folded)
            || rolePatterns.contains { folded.contains($0) }
            || instructionPatterns.contains { folded.contains($0) }
        return suspicious ? unusualTitle : title
    }

    static func line(_ text: String, max: Int = 160) -> String {
        let visible = String(String.UnicodeScalarView(text.unicodeScalars.filter { !isBidiControl($0) }))
        let folded = visible.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        let escaped = escape(folded)
        return escaped.count > max ? String(escaped.prefix(max - 1)) + "…" : escaped
    }

    static func requestBlock(_ request: String) -> String {
        "<<<REQUEST\n\(escape(request.trimmingCharacters(in: .whitespacesAndNewlines)))\nREQUEST>>>"
    }

    static func build(request: String, context: ContextSnapshot) -> String {
        var blocks: [String] = []
        let now = ISO8601Offset.format(context.now, timeZone: context.timeZone)
        blocks.append("<<<CONTEXT now=\"\(now)\" tz=\"\(line(context.timeZone.identifier))\" locale=\"\(line(context.locale))\">>>")

        if let items = context.calendar {
            blocks.append(calendarBlock(items, now: context.now, timeZone: context.timeZone))
        }
        if let items = context.reminders {
            blocks.append(remindersBlock(items, now: context.now, timeZone: context.timeZone))
        }
        if let repos = context.github {
            blocks.append(githubBlock(repos, now: context.now))
        }
        blocks.append(requestBlock(request))
        return blocks.joined(separator: "\n")
    }

    // MARK: Blocks

    static func calendarBlock(_ items: [CalendarItem], now: Date, timeZone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let today = cal.startOfDay(for: now)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        let dayAfter = cal.date(byAdding: .day, value: 2, to: today)!

        func lines(from: Date, to: Date) -> [String] {
            items.filter { $0.end > from && $0.start < to }
                .sorted { ($0.isAllDay ? 0 : 1, $0.start) < ($1.isAllDay ? 0 : 1, $1.start) }
                .prefix(20)
                .map { item in
                    let when = item.isAllDay ? "all-day" : "\(hm(item.start, cal))-\(hm(item.end, cal))"
                    var text = "\(when) \(line(scrubTitle(item.title)))"
                    if let location = item.location, !location.trimmingCharacters(in: .whitespaces).isEmpty {
                        text += " (\(line(scrubTitle(location), max: 60)))"
                    }
                    return text
                }
        }
        var out = ["<<<CALENDAR today+1", "Today:"]
        let todayLines = lines(from: today, to: tomorrow)
        out += todayLines.isEmpty ? ["(nothing)"] : todayLines
        out.append("Tomorrow:")
        let tomorrowLines = lines(from: tomorrow, to: dayAfter)
        out += tomorrowLines.isEmpty ? ["(nothing)"] : tomorrowLines
        out.append("CALENDAR>>>")
        return out.joined(separator: "\n")
    }

    static func remindersBlock(_ items: [ReminderItem], now: Date, timeZone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var out = ["<<<REMINDERS open"]
        let sorted = items.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        for item in sorted.prefix(25) {
            var text = "- \(line(scrubTitle(item.title)))"
            if let due = item.due { text += " (\(dueText(due, now: now, cal: cal)))" }
            out.append(text)
        }
        if items.isEmpty { out.append("(none)") }
        out.append("REMINDERS>>>")
        return out.joined(separator: "\n")
    }

    static func githubBlock(_ repos: [RepoStatus], now: Date) -> String {
        var out = ["<<<GITHUB SteerMesh"]
        for repo in repos {
            var parts: [String] = []
            let prs = repo.openPRs.prefix(3).map { "#\($0.number) \(line(scrubTitle($0.title, source: .pullRequest), max: 60))" }
            let noun = repo.openPRCount == 1 ? "open PR" : "open PRs"
            parts.append(prs.isEmpty ? "\(repo.openPRCount) \(noun)"
                                     : "\(repo.openPRCount) \(noun) (\(prs.joined(separator: ", ")))")
            if let sha = repo.lastMergeSHA, let at = repo.lastMergeAt {
                parts.append("last merge \(line(String(sha.prefix(7)))) \(ago(at, now: now))")
            }
            switch repo.ci {
            case .green: parts.append("CI green")
            case .red: parts.append("CI red")
            case .running: parts.append("CI running")
            case .none: parts.append("no CI")
            case .unknown: break
            }
            out.append("\(line(repo.name, max: 60)): \(parts.joined(separator: "; "))")
        }
        if repos.isEmpty { out.append("(no data)") }
        out.append("GITHUB>>>")
        return out.joined(separator: "\n")
    }

    // MARK: Formatting

    static func hm(_ date: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    static func dueText(_ due: Date, now: Date, cal: Calendar) -> String {
        let time = hm(due, cal)
        if cal.isDate(due, inSameDayAs: now) {
            return due < now ? "overdue, due today \(time)" : "due today \(time)"
        }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(due, inSameDayAs: tomorrow) {
            return "due tomorrow \(time)"
        }
        let c = cal.dateComponents([.year, .month, .day], from: due)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        return due < now ? "overdue, due \(day) \(time)" : "due \(day) \(time)"
    }

    static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<3600: return "\(max(1, Int(seconds / 60)))m ago"
        case ..<(24 * 3600): return "\(Int(seconds / 3600))h ago"
        default: return "\(Int(seconds / 86400))d ago"
        }
    }
}
