import Foundation

/// Host names as they are and as they look: enough to tell a real domain from
/// one made to be mistaken for it.
enum DomainNames {
    private static let secondLevel: Set = ["ac", "co", "com", "edu", "gob", "gov", "ltd", "me", "ne", "net", "nhs", "or", "org", "plc", "sch"]

    /// The part a person registers: `mail.example.co.uk` is `example.co.uk`.
    static func registrable(_ host: String) -> String {
        let labels = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")).split(separator: ".").map(String.init)
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let keep = labels[labels.count - 1].count == 2 && secondLevel.contains(labels[labels.count - 2]) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    static func isIPAddress(_ host: String) -> Bool {
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var four = in_addr()
        var six = in6_addr()
        return inet_pton(AF_INET, bare, &four) == 1 || inet_pton(AF_INET6, bare, &six) == 1
    }

    /// A host fit to repeat in Pippin's own words: letters, digits, dots and
    /// dashes, so it cannot carry a sentence.
    static func printable(_ host: String) -> String {
        let clean = host.lowercased().unicodeScalars.map { scalar -> Character in
            let ok = scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil || ".-:[]".unicodeScalars.contains(scalar))
            return ok ? Character(scalar) : "?"
        }
        return String(String(clean).prefix(80))
    }

    // MARK: Look-alikes

    /// Letters from other alphabets, accents and digits that read as a Latin
    /// letter. `i` and `l` are one, as `paypaI` and `paypal` are.
    private static let looksLike: [Character: Character] = {
        let groups: [(Character, String)] = [
            ("a", "аɑαàáâäåãāạ"), ("b", "ьḅ"), ("c", "сϲçć"), ("d", "ԁɗđḍ"), ("e", "еёєεèéêëēẹ3"), ("f", "ғ"), ("g", "ɡğġ"), ("h", "һհḥ"),
            ("l", "iіӏıìíîï1łḷ"), ("j", "ј"), ("k", "кκķḳ"), ("m", "мṃ"), ("n", "ոпñńṇ"), ("o", "оοօσòóôöõøọ0"), ("p", "рρ"), ("q", "ԛ"),
            ("r", "гṛ"), ("s", "ѕśšşṣ5"), ("t", "тτţṭ"), ("u", "υսùúûüụ"), ("v", "ѵνṿ"), ("w", "ԝѡẉ"), ("x", "хχ"), ("y", "уүγýÿỵ"), ("z", "žźżẓ"),
        ]
        return Dictionary(groups.flatMap { target, sources in sources.map { ($0, target) } }, uniquingKeysWith: { a, _ in a })
    }()

    /// How a label reads at a glance. Two labels with one skeleton look alike.
    static func skeleton(_ label: String) -> String {
        String(decoded(label).lowercased().precomposedStringWithCanonicalMapping.map { looksLike[$0] ?? $0 })
            .replacingOccurrences(of: "rn", with: "m").replacingOccurrences(of: "vv", with: "w")
    }

    /// One inserted, missing, changed or swapped character apart.
    static func oneEditApart(_ a: String, _ b: String) -> Bool {
        let (a, b) = (Array(a), Array(b))
        guard a != b, abs(a.count - b.count) <= 1 else { return false }
        if a.count == b.count {
            let differing = a.indices.filter { a[$0] != b[$0] }
            return differing.count == 1
                || (differing.count == 2 && differing[1] == differing[0] + 1 && a[differing[0]] == b[differing[1]] && a[differing[1]] == b[differing[0]])
        }
        let head = zip(a, b).prefix { $0 == $1 }.count
        let tail = zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count
        return head + tail >= min(a.count, b.count)
    }

    /// Punycode label (`xn--…`, RFC 3492) as it is displayed; anything else unchanged.
    static func decoded(_ label: String) -> String {
        guard label.lowercased().hasPrefix("xn--"), label.count <= 63 else { return label }
        let input = Array(label.lowercased().dropFirst(4).unicodeScalars)
        let dash = input.lastIndex(of: "-")
        var output = dash.map { Array(input[..<$0]) } ?? []
        var (n, i, bias) = (128, 0, 72)
        var index = dash.map { $0 + 1 } ?? 0
        while index < input.count {
            let start = i
            var (weight, k) = (1, 36)
            while true {
                guard index < input.count else { return label }
                let value = Int(input[index].value)
                index += 1
                let digit: Int
                switch value {
                case 97 ... 122: digit = value - 97
                case 48 ... 57: digit = value - 22
                default: return label
                }
                i += digit * weight
                let threshold = k <= bias ? 1 : k >= bias + 26 ? 26 : k - bias
                if digit < threshold { break }
                weight *= 36 - threshold
                k += 36
                guard weight < 1 << 40, i < 1 << 40 else { return label }
            }
            let count = output.count + 1
            var delta = start == 0 ? i / 700 : (i - start) / 2
            delta += delta / count
            var step = 0
            while delta > 455 { delta /= 35; step += 36 }
            bias = step + 36 * delta / (delta + 38)
            n += i / count
            i %= count
            guard let scalar = Unicode.Scalar(UInt32(clamping: n)) else { return label }
            output.insert(scalar, at: i)
            i += 1
        }
        return String(String.UnicodeScalarView(output))
    }
}
