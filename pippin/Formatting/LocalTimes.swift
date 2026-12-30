import Foundation

/// Every instant in an agent answer in this Mac's own time, with its offset:
/// `2027-01-08T15:00:00-05:00` instead of `2027-01-08T20:00:00Z`. Both name the
/// same moment, but a small model reads the UTC one aloud as 8 PM, and an
/// evening event lands on the next day.
enum LocalTimes {
    /// Rewrites values that are a UTC instant and nothing else. A date inside a
    /// text is left alone: its closing quote is escaped, so it never matches.
    static func rewrite(_ json: String, zone: TimeZone = .current) -> String {
        guard json.contains("Z\"") else { return json }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = zone
        let reader = ISO8601DateFormatter()
        var out = [UInt8]()
        let bytes = Array(json.utf8)
        out.reserveCapacity(bytes.count + 256)
        var copied = 0
        var index = 0
        while let end = bytes[index...].firstIndex(of: UInt8(ascii: "Z")) {
            index = end + 1
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\""),
                  let start = bytes[max(copied, end - 32) ..< end].lastIndex(of: UInt8(ascii: "\"")), start <= end - 20,
                  bytes[start + 1 ..< start + 20].elementsEqual(pattern, by: { $1 == 0 ? (48 ... 57).contains($0) : $0 == $1 }),
                  start + 20 == end || bytes[start + 20] == UInt8(ascii: "."),
                  let date = reader.date(from: String(decoding: bytes[start + 1 ..< start + 20], as: UTF8.self) + "Z")
            else { continue }
            out += bytes[copied ... start]
            out += formatter.string(from: date).utf8
            copied = index
        }
        out += bytes[copied...]
        return String(decoding: out, as: UTF8.self)
    }

    /// `dddd-dd-ddTdd:dd:dd`, with 0 for a digit.
    private static let pattern: [UInt8] = "dddd-dd-ddTdd:dd:dd".utf8.map { $0 == UInt8(ascii: "d") ? 0 : $0 }
}
