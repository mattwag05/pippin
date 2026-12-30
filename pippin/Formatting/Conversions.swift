import CryptoKit
import Foundation

// Small conversions shared by the bridges and stores.

extension Data {
    /// SHA-256 as 64 lowercase hex digits.
    var sha256Hex: String {
        SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined()
    }
}

extension String {
    /// SHA-256 of the UTF-8 bytes, as 64 lowercase hex digits.
    var sha256Hex: String { Data(utf8).sha256Hex }

    /// Escapes `%`, `_` and the escape character itself, so a user's text is a
    /// literal in a `LIKE ... ESCAPE '\\'` clause.
    var likeEscaped: String {
        replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}

/// ISO 8601 instants with fractional seconds, the form Mail and Notes rows carry.
enum ISODate {
    static func fractional() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    /// Parses an instant with or without fractional seconds.
    static func parse(_ text: String) -> Date? {
        fractional().date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
