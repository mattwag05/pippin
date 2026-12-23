import Foundation

/// Parse a user-supplied URL argument, rejecting text that only looks like one.
///
/// `URL(string:)` percent-encodes whatever it can, so "not a url" comes back as
/// `not%20a%20url` and "example.com/event" as a relative URL. Both then saved
/// without complaint and the caller got `ok` (pippin-bw8f). Requiring an
/// absolute URL, a scheme plus something after it, is what a URL argument means
/// to a person typing it: scheme-bearing links (`https:`, `mailto:`, `tel:`,
/// `zoomus:`) pass, bare hostnames and prose do not.
///
/// Web URLs also need a host, so `https://` is rejected rather than stored as a
/// URL with no destination.
func parseURLArgument(_ raw: String) -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
    else { return nil }

    guard let colon = trimmed.firstIndex(of: ":") else { return nil }
    let scheme = trimmed[trimmed.startIndex ..< colon]
    // RFC 3986 scheme: a letter, then letters, digits, "+", "-" or ".". Two
    // characters minimum so a bare "C:" drive-letter prefix is not mistaken for
    // one.
    guard scheme.count >= 2,
          scheme.first?.isLetter == true,
          scheme.allSatisfy({ character in
              character.isASCII && (character.isLetter || character.isNumber || "+-.".contains(character))
          })
    else { return nil }

    let rest = trimmed[trimmed.index(after: colon)...]
    guard !rest.isEmpty else { return nil }

    guard let url = URL(string: trimmed) else { return nil }
    let lowercased = scheme.lowercased()
    if lowercased == "http" || lowercased == "https" {
        guard let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host, !host.isEmpty else {
            return nil
        }
    }
    return url
}

/// The message every caller shows when `parseURLArgument` rejects a value.
let urlArgumentHint = "must be an absolute URL with a scheme, like https://example.com/event"
