import Foundation

/// A comic's file name, read as a title: series, number, year.
///
/// `Batman - Legends of the Dark Knight #208 (2006).cbz` → series
/// "Batman - Legends of the Dark Knight", issue "208", year "2006".
/// Release tags, page counts and leading zeros are dropped; the series keeps
/// the spelling it has on disk.
struct ComicTitle: Equatable {
    var series: String
    /// The number without leading zeros: "208", "23.1", "616a", "-1", "½".
    var issue: String?
    var year: String?
    /// What the number counts: "#", "Vol. ", "Book ", "Episode "…
    var numbering = "#"
    /// A name of its own after the number: "Seed of Destruction".
    var subtitle: String?
    /// Tells apart runs that share a name: "1940" and "2011" for Batman.
    var volume: String?

    /// Reads the file name and, for the run, the folder: "(1940) Batman".
    init(url: URL) {
        self.init(fileName: url.deletingPathExtension().lastPathComponent)
        if volume == nil { volume = Self.year(inFolder: url.deletingLastPathComponent().lastPathComponent) }
    }

    init(fileName: String) {
        var text = Self.spaced(fileName)
        series = ""

        // "200004 Wolverine v1 149": year and month in front.
        if let m = Self.datePrefix.first(in: text) {
            year = m[1]
            text = String(text.dropFirst(m[0]!.count))
        }
        // "02.Batman Master of the Future": a reading-order prefix.
        if let m = Self.orderPrefix.first(in: text) { text = String(text.dropFirst(m[0]!.count)) }
        // "… ┃ Mike Mignola": credits after a bar.
        if let bar = text.firstIndex(where: { "┃|".contains($0) }) { text = String(text[..<bar]) }

        // Everything from the first bracket on is year, tags and noise.
        var head = text, tail = ""
        if let open = text.firstIndex(where: { "([{".contains($0) }), open != text.startIndex {
            head = String(text[..<open]); tail = String(text[open...])
        }
        if let m = Self.bracketYear.first(in: tail) { year = m[1] }

        if let m = Self.yearVolume.first(in: head) {               // "Vol.2015"
            volume = m[1]
            head = head.replacingOccurrences(of: m[0]!, with: " ")
        }
        head = Self.tidy(head)

        if let m = Self.hash.first(in: head) {                     // "#208", "#1.MU", "#½"
            setNumber(m[2]!)
            head = Self.tidy(m[1]!)
            subtitle = Self.nonEmpty(Self.tidy(Self.hash.strippingNumbers(from: m[3] ?? "")))
            takeRunNumber(&head)
        } else if let m = Self.labelled.first(in: head) {          // "Vol. 2 - Dracula Trilogy", "Book 01"
            numbering = Self.label(m[2]!)
            setNumber(m[3]!)
            head = Self.tidy(m[1]!)
            subtitle = Self.nonEmpty(Self.tidy(m[4] ?? ""))
        } else if let m = Self.numberBeforeName.first(in: head) {  // "Marvel Graphic Novel 024 - Love and War"
            setNumber(m[2]!)
            head = Self.tidy(m[1]!)
            subtitle = Self.nonEmpty(Self.tidy(m[3]!))
        } else if let m = Self.trailing.first(in: head), Self.isIssue(m, dated: year != nil) {   // "100 Bullets 001", "… 1 of 6"
            setNumber(m[2]!)
            head = Self.tidy(m[1]!)
            takeRunNumber(&head)
        } else if let m = Self.afterYear.first(in: tail) {         // "Nosferatu (1999) #001", "X-Men (1991) Annual 1"
            setNumber(m[2]!)
            if let kind = m[1] { head += " " + kind.trimmingCharacters(in: .whitespaces) }
        }

        // "The Megazine - 01 Meg" + 1, "Case Files - 11" + Vol. 11: the number said twice.
        if let issue, let m = Self.repeated.first(in: head), Self.trimZeros(m[2]!) == issue { head = Self.tidy(m[1]!) }

        series = head.isEmpty ? Self.tidy(text) : head
        if series.isEmpty { series = fileName }
    }

    // MARK: - Showing it

    /// "#208", "Vol. 2", or nil.
    var number: String? { issue.map { numbering + $0 } }

    /// "#208 · 2006", or an empty string when the name carries neither.
    var detail: String { [number, subtitle, year].compactMap { $0 }.joined(separator: " · ") }

    /// One line for the reader's title: "Legends of the Dark Knight #208".
    var short: String { number.map { "\(series) \($0)" } ?? series }

    /// The number as a value, for ordering: "616a" → 616, "½" → 0.5, "23.1" → 23.1.
    var order: Double {
        guard let issue else { return -.infinity }
        if issue == "½" || issue == "1/2" { return 0.5 }
        if issue.hasSuffix("½") { return (Double(issue.dropLast()) ?? 0) + 0.5 }
        return Self.leadingNumber.first(in: issue).flatMap { Double($0[0]!) } ?? 0
    }

    // MARK: - Reading it

    private mutating func setNumber(_ raw: String) { issue = Self.trimZeros(raw) }

    /// "Wolverine v1" in front of an issue number is the run, not a book.
    private mutating func takeRunNumber(_ head: inout String) {
        guard let m = Self.run.first(in: head) else { return }
        if volume == nil { volume = "v" + Self.trimZeros(m[2]!) }
        head = Self.tidy(m[1]!)
    }

    private static func label(_ raw: String) -> String {
        let word = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return word.hasPrefix("v") ? "Vol. " : word.prefix(1).uppercased() + word.dropFirst() + " "
    }

    /// "001" → "1", "000" → "0", "-001" → "-1", "023.1" → "23.1".
    private static func trimZeros(_ raw: String) -> String {
        let negative = raw.hasPrefix("-")
        var digits = Substring(negative ? raw.dropFirst() : raw[...])
        while let last = digits.last, ".-,".contains(last) { digits.removeLast() }
        while digits.count > 1, digits.first == "0", digits.dropFirst().first?.isNumber == true { digits.removeFirst() }
        return (negative ? "-" : "") + digits
    }

    /// Whether a bare number at the end counts issues. "Year 100", "New 52",
    /// "300" and "Space 1999" are names.
    private static func isIssue(_ m: [String?], dated: Bool) -> Bool {
        let before = tidy(m[1]!), number = m[2]!
        if before.isEmpty || m[1]!.trimmingCharacters(in: .whitespaces).hasSuffix("-") && !number.hasPrefix("0") { return false }
        if m[3] != nil || number.hasPrefix("0") { return true }
        if number.count == 4, let n = Int(number), (1900...2100).contains(n) { return false }
        let last = before.split(separator: " ").last?.lowercased() ?? ""
        return !["year", "new", "earth", "area", "page", "level", "studio", "anno", "and", "&", "of"].contains(last)
    }

    /// Underscores and dots used as spaces; "Dredd_ The" stood for "Dredd: The".
    private static func spaced(_ name: String) -> String {
        var s = name
        if s.contains("_") {
            s = s.replacingOccurrences(of: "_ ", with: ": ").replacingOccurrences(of: "_", with: " ")
        }
        if !s.contains(" "), s.filter({ $0 == "." }).count > 1 { s = s.replacingOccurrences(of: ".", with: " ") }
        return s
    }

    private static let edges = CharacterSet(charactersIn: " -–—,:.").union(.whitespacesAndNewlines)

    private static func tidy(_ s: String) -> String {
        var out = s.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: edges)
        // A closing full stop belongs to "K.O." and "S.H.I.E.L.D.".
        if s.contains(out + "."), out.dropLast().last == "." { out += "." }
        return out
    }

    private static func nonEmpty(_ s: String) -> String? { s.isEmpty ? nil : s }

    static func year(inFolder name: String) -> String? { bracketYear.first(in: name).flatMap { $0[1] } }

    // MARK: - Patterns

    private static let n = #"-?\d+(?:\.\d+|\.[A-Z]{1,3}\b)?[a-z]?(?![a-z\d])½?|\d*½|1/2"#
    private static let datePrefix = Pattern(#"^((?:19|20)\d\d)(?:0\d|1[0-2]) (?=\D)"#)
    private static let orderPrefix = Pattern(#"^\d{1,3}\.(?=[A-Za-z])"#)
    private static let bracketYear = Pattern(#"[(\[{_](?:[^)\]}]*?[^\d)\]}])??((?:19|20)\d\d)(?!\d)"#)
    private static let yearVolume = Pattern(#"\bvol(?:ume)?\.? ?((?:19|20)\d\d)\b"#)
    private static let hash = Pattern(#"^(.*?) ?# ?(\#(n))(.*)$"#)
    private static let labelled = Pattern(#"^(.+?)[ -]+(volume|vol\.?|v|book|episode|part|chapter|prog|tome) ?(\d+)(?: *[-:] *(.+)|)$"#)
    private static let numberBeforeName = Pattern(#"^(.*\p{L}.*?) (0\d+) - (.+)$"#)
    private static let trailing = Pattern(#"^(.*?)(?:(?<= )|^)(\#(n))( of \d+)?$"#)
    private static let afterYear = Pattern(#"^[(\[{][^)\]}]*[)\]}] *((?:annual|special) )?#?(\#(n))(?= *(?:$|[(\[{]))"#)
    private static let run = Pattern(#"^(.+?) (?:v|vol\.? ?|volume )(\d{1,2})$"#)
    private static let repeated = Pattern(#"^(.*\S) *- *(\d+)(?: \p{L}+)?$"#)
    private static let leadingNumber = Pattern(#"^-?\d+(?:\.\d+)?"#)
}

/// A compiled, case-insensitive pattern.
private struct Pattern {
    let regex: NSRegularExpression
    init(_ pattern: String) { regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive) }

    /// The first match's groups; group 0 is the whole match.
    func first(in s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
    }

    /// `s` up to its next number sign: "Batman Day Special #000" → "Batman Day Special".
    func strippingNumbers(from s: String) -> String { first(in: s).flatMap { $0[1] } ?? s }
}
