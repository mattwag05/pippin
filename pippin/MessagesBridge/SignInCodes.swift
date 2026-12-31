import Foundation

/// Takes one-time codes out of the message text an agent gets. A code that
/// arrives by text is half of a sign-in, so an agent that reads the user's
/// conversations must not come by one. The owner's own commands show the text
/// as it is, and `messages.showCodesToAgents` in the config turns this off.
///
/// It goes by wording, so it is a help and not a guarantee: a code sent with
/// no word about what it is for can get through, and so can a sign-in link.
enum SignInCodes {
    static let mark = "[code hidden]"

    /// Whether the current caller's reads leave codes out.
    static func hidden(
        config: PippinConfig?, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        CallerIdentity.currentId(environment) != nil && config?.messages?.showCodesToAgents != true
    }

    /// The name of the mark Messages itself puts on a one-time code when it
    /// offers to fill it in, as it appears in the stored `attributedBody`.
    private static let appleMark = Data("OneTimeCode".utf8)

    /// Wording that only comes with a sign-in, in the languages the mail rules know and a few more.
    private static let signIn = OutsideText.wording(
        #"\b(?:verification|verify|security|sign-?in|log-?in|one-?time|access|auth\w*|2fa|mfa|two-?(?:factor|step)|activation|confirmation|reset|temporary|(?:\d|four|five|six|eight)[- ]digit) (?:\w+ ){0,2}(?:code|passcode|pin|password)s?\b"#
            + #"|\b(?:otp|passcode)\b|\b(?:verification|security|pin) number\b|\b(?:code|pin|use|enter|type)\b[^.!?\n]{0,30}\bto (?:verify|log ?-?in|sign ?-?in|confirm|reset|authenti\w+|activate|continue)\b"#
            + #"|\bto (?:verify|log in|sign in|confirm|reset|authenticate)\b[^.!?\n]{0,60}\b(?:code|pin|enter|use)\b"#
            + #"|\b(?:código|codigo|codice|kode|kodu?|verificatiecode|(?:sicherheits|bestätigungs|anmelde|einmal|zugangs|verifizierungs|freischalt)code)\b"#
            + #"|\bcode (?:de|d'|d’) ?(?:sécurité|vérification|confirmation|connexion|validation|accès)"#
            + #"|код|пароль|验证码|驗證碼|校验码|認証|確認コード|인증"#
    )
    /// A code beside a warning to keep it private or that it runs out.
    private static let keepPrivate = OutsideText.wording(
        #"\b(?:code|pin)\b[\s\S]{0,160}\b(?:do ?n[o'’]t share|do not share|never share|not share|don[’']t give|never ask|expires?|valid for|if you did(?:n[’']t| not) request|teilen sie|weitergeben|no (?:lo |la )?compart\w+|ne (?:le |la )?partagez)\b"#
            + #"|\b(?:do ?n[o'’]t share|do not share|never share)\b[\s\S]{0,80}\b(?:code|pin)\b"#
    )
    /// "Your Acme code is 123456": a code of five digits or more, unless it opens a door or a parcel locker.
    private static let yourCode = OutsideText.wording(
        #"\b(?:your|ihr|dein|votre|ton)\b[^.!?\n]{0,40}\bcode\b|\bcode(?: (?:is|lautet|ist|est)\b| ?:)|\bcode \d"#
    )
    private static let otherCode = OutsideText.wording(
        #"\b(?:pick-?up|locker|gate|door|garage|building|lock ?box|entry|promo\w*|discount|coupon|referral|offer|invite|zip|area|postal|post|dress|booking|reservation|order|tracking|qr|bar|color|colour|error|country|product|item|class|wi-?fi) code\b"#
    )
    /// The message is a six-digit number and nothing else.
    private static let alone = OutsideText.regex(#"^\s*(?:[A-Z]{1,3}-)?\d{3}[ -]?\d{3}\s*$"#)

    /// 4 to 10 digits, in one run or in groups, not part of a longer number, a price or a time.
    private static let digits = OutsideText.regex(
        #"(?<![\d$€£+])(?<!\d[.,:/-])(?:[A-Z]{1,3}-)?(?:\d{3}[ -]\d{3,4}|\d(?:[ -]\d){3,9}|\d{4,10})(?![\d-])(?![.,:]\d\d)"#
    )
    private static let longDigits = OutsideText.regex(
        #"(?<![\d$€£+])(?<!\d[.,:/-])(?:[A-Z]{1,3}-)?(?:\d{3}[ -]\d{3,4}|\d(?:[ -]\d){4,9}|\d{5,10})(?![\d-])(?![.,:]\d\d)"#
    )
    /// Capitals and digits mixed (`F7K2P`), or whatever stands right after "code is" or "password:".
    private static let mixed = caseSensitive(#"\b(?=[A-Z]*\d)(?=\d*[A-Z])[A-Z0-9]{5,10}\b"#)
    private static let named = caseSensitive(
        #"(?i:\b(?:code|passcode|pin|otp)(?: is)?:?\s+)([A-Z0-9]{4,10}|(?=[A-Za-z]*\d)[A-Za-z0-9]{4,12})\b|(?i:\b(?:password|passcode)(?: is)?:?\s+)(?=\S*\d)(\S{4,40})"#
    )

    private static func caseSensitive(_ pattern: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern) } catch { fatalError("invalid pattern: \(pattern)") }
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// `text` with its sign-in codes replaced. `attributedBody` is the stored
    /// message, which carries Messages' own mark when it saw a code.
    static func hide(in text: String, attributedBody: Data? = nil) -> String {
        let words = OutsideText.plain(text)
        let otherKind = matches(otherCode, words)
        if attributedBody?.range(of: appleMark) != nil || matches(signIn, words) || (!otherKind && matches(keepPrivate, words)) {
            return everyCopy(replace(named, in: replace(mixed, in: replace(digits, in: text))), of: text, by: named)
        }
        if matches(alone, text) { return mark }
        guard !otherKind, matches(yourCode, words) else { return text }
        return replace(longDigits, in: text)
    }

    /// A code of letters only is known by the words before it. Hide it wherever else it stands.
    private static func everyCopy(_ result: String, of text: String, by pattern: NSRegularExpression) -> String {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reduce(result) { result, match in
            guard let range = (1 ..< match.numberOfRanges).lazy.compactMap({ Range(match.range(at: $0), in: text) }).first else { return result }
            let code = NSRegularExpression.escapedPattern(for: String(text[range]))
            return result.replacingOccurrences(of: #"(?<!\w)\#(code)(?!\w)"#, with: mark, options: .regularExpression)
        }
    }

    /// Replaces the first group that matched, or the whole match when there is none.
    private static func replace(_ pattern: NSRegularExpression, in text: String) -> String {
        var result = text
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let groups = (1 ..< max(1, match.numberOfRanges)).map { match.range(at: $0) }.filter { $0.location != NSNotFound }
            guard let range = Range(groups.first ?? match.range, in: result) else { continue }
            result.replaceSubrange(range, with: mark)
        }
        return result
    }
}
