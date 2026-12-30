import Foundation

/// Text written by other people, cleaned of what a person reading it would
/// never see. An agent reads every character, so characters that draw nothing
/// are a way to say something to the agent alone.
enum OutsideText {
    /// Characters that draw nothing and carry no meaning in ordinary text.
    /// Joiners (U+200C, U+200D) stay: Persian, Indic scripts and emoji need them.
    private static func isInvisible(_ value: UInt32) -> Bool {
        switch value {
        case 0x00AD, 0x180E, 0x200B, 0x202D, 0x202E, 0x2060 ... 0x2064, 0x206A ... 0x206F, 0xFEFF, 0xFFF9 ... 0xFFFB, 0xE0000 ... 0xE007F: true
        default: false
        }
    }

    private static func isVariationSelector(_ value: UInt32) -> Bool {
        (0xFE00 ... 0xFE0F).contains(value) || (0xE0100 ... 0xE01EF).contains(value)
    }

    /// `text` without invisible characters, and how many went. A variation
    /// selector follows one character; a run of them is a hidden message. The
    /// flags of England, Scotland and Wales are spelled with tag characters.
    static func visible(_ text: String) -> (text: String, removed: Int) {
        guard text.utf8.contains(where: { $0 >= 0xC2 }),
              text.unicodeScalars.contains(where: { isInvisible($0.value) || isVariationSelector($0.value) })
        else { return (text, 0) }
        var kept = String.UnicodeScalarView()
        var removed = 0
        var previousWasSelector = false
        var inFlag = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value == 0x1F3F4 { inFlag = true } else if !(0xE0020 ... 0xE007F).contains(value) { inFlag = false }
            let selector = isVariationSelector(value)
            if (isInvisible(value) && !inFlag) || (selector && previousWasSelector) {
                removed += 1
            } else {
                kept.append(scalar)
            }
            previousWasSelector = selector
        }
        return (String(kept), removed)
    }

    // MARK: Hidden HTML

    /// Text in an HTML body that a mail reader does not show.
    struct Hidden: Equatable {
        /// Not displayed at all (`display:none`, zero size, `hidden`).
        var undisplayed: [String] = []
        /// White or see-through text, which is hidden only on a matching
        /// background, and comments. Checked, but not proof of anything.
        var faint: [String] = []
        /// Undisplayed passages that the message also shows.
        var alsoShown: Set<String> = []

        /// What can leave the body without losing a word the reader sees.
        var removable: [String] { undisplayed.filter { !alsoShown.contains($0) } }
    }

    private static let voidTags: Set = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]
    private static let skippedTags: Set = ["style", "script", "head", "title"]
    private static let undisplayedStyle = regex(
        #"display\s*:\s*none|visibility\s*:\s*hidden|font-size\s*:\s*0*(?:\.\d+)?(?:px|pt|em|rem|%)?\s*(?:;|!|$)|(?<![-\w])(?:max-)?(?:height|width)\s*:\s*0(?:px|pt|em|%)?\s*(?:;|!|$)|mso-hide\s*:\s*all|(?:text-indent|left|top)\s*:\s*-\d{3,}"#
    )
    private static let faintStyle = regex(
        #"(?<![-\w])color\s*:\s*(?:#fff(?:fff)?\b|white\b|transparent\b|rgba?\(\s*255\s*,\s*255\s*,\s*255)|opacity\s*:\s*0(?:\.0\d*)?\s*(?:;|!|$)|font-size\s*:\s*1px"#
    )
    private static let styleAttribute = regex(#"\bstyle\s*=\s*(?:"([^"]*)"|'([^']*)')"#)
    private static let hiddenAttribute = regex(#"\shidden(?:\s|=|/|$)"#)

    /// For constant patterns: one that does not compile is a programming error the tests hit.
    static func regex(_ pattern: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) } catch {
            fatalError("invalid pattern: \(pattern)")
        }
    }

    /// A pattern for `plain` text: written with accents, it matches words typed without
    /// them too (`Rückerstattung`, `Rueckerstattung`, `Ruckerstattung`).
    static func wording(_ pattern: String) -> NSRegularExpression {
        var pattern = pattern
        for (letter, plain) in ["ä": "ae?", "ö": "oe?", "ü": "ue?", "ß": "(?:ss|ß)"] { pattern = pattern.replacingOccurrences(of: letter, with: plain) }
        return regex(plain(pattern))
    }

    /// `text` without accents.
    static func plain(_ text: String) -> String {
        text.utf8.allSatisfy { $0 < 0x80 } ? text : text.folding(options: .diacriticInsensitive, locale: nil)
    }

    static func hiddenText(inHTML html: String) -> Hidden {
        var found = Hidden()
        var shown = ""
        var open: [(name: String, undisplayed: Bool, faint: Bool, skipped: Bool)] = []
        reading: for token in tokens(inHTML: html) {
            switch token {
            case let .comment(text):
                found.faint.append(text)
            case let .text(raw):
                guard !open.contains(where: \.skipped) else { continue }
                let undisplayed = open.contains(where: \.undisplayed)
                let faint = open.contains(where: \.faint)
                let text = decodeEntities(raw).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !undisplayed { shown += text + " " }
                guard undisplayed || faint, text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                if undisplayed { found.undisplayed.append(text) } else { found.faint.append(text) }
            case let .close(name):
                if let index = open.lastIndex(where: { $0.name == name }) { open.removeSubrange(index...) }
            case let .open(name, attributes):
                guard !voidTags.contains(name), !attributes.hasSuffix("/") else { continue }
                let whole = NSRange(attributes.startIndex..., in: attributes)
                let style = value(styleAttribute, in: attributes) ?? ""
                let styleRange = NSRange(style.startIndex..., in: style)
                open.append((
                    name,
                    undisplayedStyle.firstMatch(in: style, range: styleRange) != nil || hiddenAttribute.firstMatch(in: attributes, range: whole) != nil,
                    faintStyle.firstMatch(in: style, range: styleRange) != nil,
                    skippedTags.contains(name)
                ))
                // No real message nests this deep.
                if open.count > 400 { break reading }
            }
        }
        found.alsoShown = Set(found.undisplayed.filter(shown.contains))
        return found
    }

    /// The first capture of `pattern` that matched.
    static func value(_ pattern: NSRegularExpression, in text: String) -> String? {
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1 ..< match.numberOfRanges).lazy.compactMap { Range(match.range(at: $0), in: text) }.first.map { String(text[$0]) }
    }

    enum HTMLToken: Equatable {
        case text(String), open(name: String, attributes: String), close(String), comment(String)
    }

    /// The tags and text of `html` in one forward pass, so damaged or hostile
    /// markup costs no more to read than its length. Like a browser, an unclosed
    /// tag or comment runs to the end.
    static func tokens(inHTML html: String) -> [HTMLToken] {
        // Enough of any real message; a longer one is read no further.
        let bytes = Array(html.utf8.prefix(1_000_000))
        var tokens: [HTMLToken] = []
        var index = 0
        var textStart = 0
        func string(_ from: Int, _ to: Int) -> String { String(decoding: bytes[from ..< to], as: UTF8.self) }
        func isLetter(_ at: Int) -> Bool { at < bytes.count && (0x41 ... 0x5A).contains(bytes[at] & 0xDF) }
        func flush(_ to: Int) { if to > textStart { tokens.append(.text(string(textStart, to))) } }

        while index < bytes.count, tokens.count < 200_000 {
            guard bytes[index] == UInt8(ascii: "<") else { index += 1; continue }
            if index + 3 < bytes.count, bytes[index + 1] == UInt8(ascii: "!"), bytes[index + 2] == UInt8(ascii: "-"), bytes[index + 3] == UInt8(ascii: "-") {
                flush(index)
                var end = index + 4
                while end < bytes.count, !(bytes[end] == UInt8(ascii: ">") && bytes[end - 1] == UInt8(ascii: "-") && bytes[end - 2] == UInt8(ascii: "-")) { end += 1 }
                tokens.append(.comment(string(index + 4, end)))
                index = min(end + 1, bytes.count)
                textStart = index
                continue
            }
            let closing = index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "/")
            let nameStart = index + (closing ? 2 : 1)
            guard isLetter(nameStart) else { index += 1; continue }
            flush(index)
            var nameEnd = nameStart
            while nameEnd < bytes.count, isLetter(nameEnd) || (0x30 ... 0x39).contains(bytes[nameEnd]) || bytes[nameEnd] == UInt8(ascii: "-") { nameEnd += 1 }
            var end = nameEnd
            var quote: UInt8 = 0
            while end < bytes.count {
                let byte = bytes[end]
                if quote != 0 {
                    if byte == quote { quote = 0 }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                } else if byte == UInt8(ascii: ">") {
                    break
                }
                end += 1
            }
            let name = string(nameStart, nameEnd).lowercased()
            tokens.append(closing ? .close(name) : .open(name: name, attributes: string(nameEnd, end)))
            index = min(end + 1, bytes.count)
            textStart = index
        }
        flush(bytes.count)
        return tokens
    }

    /// `body` without the passages its HTML never displayed.
    static func removing(_ passages: [String], from body: String) -> (text: String, removed: Int) {
        var text = body
        var removed = 0
        for passage in Set(passages).sorted(by: { $0.count > $1.count }).prefix(50) where passage.count >= 12 {
            let words = passage.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            guard let pattern = try? NSRegularExpression(pattern: words.joined(separator: #"\s+"#)) else { continue }
            let next = pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            removed += text.count - next.count
            text = next
        }
        return (text, removed)
    }

    private static let entity = regex(#"&(#x?[0-9a-f]{1,6}|[a-z]{2,8});"#)
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "zwnj": "", "zwj": "", "shy": "",
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var last = text.startIndex
        for match in entity.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let name = Range(match.range(at: 1), in: text) else { continue }
            result += text[last ..< whole.lowerBound]
            last = whole.upperBound
            let key = text[name].lowercased()
            if key.hasPrefix("#") {
                let digits = key.dropFirst()
                let value = digits.hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                result += value.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
            } else {
                result += named[key] ?? String(text[whole])
            }
        }
        return result + text[last...]
    }
}
