import Foundation

/// Pippin's own remarks about outside text, sent beside `data` and never in
/// it, so nothing a sender writes can pass for one. `note` is Pippin's fixed
/// wording; the only outside text it can hold is a bare host name.
public struct SecurityNote: Codable, Sendable, Equatable {
    public let kind: String
    public let note: String
    /// The message it is about.
    public let messageId: String?

    enum CodingKeys: String, CodingKey {
        case kind, note
        case messageId = "message_id"
    }
}

/// Rules that point out possible scams. They read what is already on this Mac:
/// no link is opened, no address looked up and nothing sent to a model. A rule
/// that fires is a reason to check, not proof, and silence is not a clean bill
/// of health, so every note says "possible".
enum MailRisk {
    // MARK: Known names

    private struct Brand {
        let name: String
        let domains: Set<String>
        /// The name is also an ordinary word, so it counts misspelled or beside an office word ("Apple Support").
        var isWord = false
    }

    private static let brands: [Brand] = [
        Brand(name: "paypal", domains: ["paypal.com", "paypal.me", "paypal-communication.com", "paypalobjects.com"]),
        Brand(name: "microsoft", domains: ["microsoft.com", "microsoftonline.com", "microsoftemail.com", "office.com", "office365.com", "outlook.com", "live.com", "azure.com", "sharepoint.com", "sharepointonline.com", "microsoft365.com", "microsoftstoreemail.com", "microsoftteams.com"]),
        Brand(name: "office365", domains: ["office365.com", "office.com", "microsoft.com"]),
        Brand(name: "outlook", domains: ["outlook.com", "microsoft.com", "live.com", "office.com"], isWord: true),
        Brand(name: "google", domains: ["google.com", "gmail.com", "googlemail.com", "googleapis.com", "googleusercontent.com", "googlegroups.com", "google.org", "youtube.com", "goo.gl", "withgoogle.com"]),
        Brand(name: "gmail", domains: ["gmail.com", "google.com", "googlemail.com"]),
        Brand(name: "amazon", domains: ["amazon.com", "amazonses.com", "amazonaws.com", "amazonpay.com", "a.co", "aboutamazon.com", "audible.com"], isWord: true),
        Brand(name: "apple", domains: ["apple.com", "icloud.com", "me.com", "mac.com", "itunes.com"], isWord: true),
        Brand(name: "icloud", domains: ["icloud.com", "apple.com", "me.com"]),
        Brand(name: "netflix", domains: ["netflix.com", "nflxext.com"]),
        Brand(name: "docusign", domains: ["docusign.com", "docusign.net"]),
        Brand(name: "facebook", domains: ["facebook.com", "facebookmail.com", "meta.com", "fb.com"]),
        Brand(name: "instagram", domains: ["instagram.com", "facebookmail.com", "meta.com"]),
        Brand(name: "whatsapp", domains: ["whatsapp.com", "facebookmail.com", "meta.com"]),
        Brand(name: "linkedin", domains: ["linkedin.com", "lnkd.in"]),
        Brand(name: "dropbox", domains: ["dropbox.com", "dropboxmail.com"]),
        Brand(name: "venmo", domains: ["venmo.com", "paypal.com"]),
        Brand(name: "zelle", domains: ["zellepay.com", "zelle.com"]),
        Brand(name: "coinbase", domains: ["coinbase.com"]),
        Brand(name: "wellsfargo", domains: ["wellsfargo.com", "wellsfargoemail.com"]),
        Brand(name: "bankofamerica", domains: ["bankofamerica.com", "bofa.com"]),
        Brand(name: "chase", domains: ["chase.com", "jpmorgan.com", "jpmchase.com"], isWord: true),
        Brand(name: "citibank", domains: ["citi.com", "citibank.com"]),
        Brand(name: "capitalone", domains: ["capitalone.com"]),
        Brand(name: "americanexpress", domains: ["americanexpress.com", "aexp.com"]),
        Brand(name: "fidelity", domains: ["fidelity.com", "fidelityinvestments.com"], isWord: true),
        Brand(name: "schwab", domains: ["schwab.com"]),
        Brand(name: "usps", domains: ["usps.com", "usps.gov"]),
        Brand(name: "fedex", domains: ["fedex.com"]),
        Brand(name: "irs", domains: ["irs.gov"]),
        Brand(name: "intuit", domains: ["intuit.com", "quickbooks.com", "turbotax.com"]),
        Brand(name: "quickbooks", domains: ["quickbooks.com", "intuit.com"]),
        Brand(name: "adobe", domains: ["adobe.com", "adobesign.com"], isWord: true),
        Brand(name: "github", domains: ["github.com", "githubusercontent.com", "github.io", "github.dev", "github.blog", "githubstatus.com", "githubapp.com"]),
        Brand(name: "verizon", domains: ["verizon.com", "verizonwireless.com", "vzw.com"]),
        Brand(name: "comcast", domains: ["comcast.com", "comcast.net", "xfinity.com"]),
        Brand(name: "norton", domains: ["norton.com", "nortonlifelock.com"], isWord: true),
        Brand(name: "mcafee", domains: ["mcafee.com"]),
        Brand(name: "geeksquad", domains: ["bestbuy.com", "geeksquad.com"]),
        Brand(name: "bestbuy", domains: ["bestbuy.com"]),
        Brand(name: "dhl", domains: ["dhl.com", "dhl.de", "deutschepost.de"]),
        Brand(name: "ups", domains: ["ups.com", "upsemail.com"], isWord: true),
        Brand(name: "dpd", domains: ["dpd.com", "dpd.co.uk", "dpd.de", "dpd.fr"]),
        Brand(name: "onedrive", domains: ["onedrive.com", "live.com", "microsoft.com", "sharepoint.com", "sharepointonline.com"]),
        Brand(name: "sharepoint", domains: ["sharepoint.com", "sharepointonline.com", "microsoft.com"]),
        Brand(name: "redcross", domains: ["redcross.org", "redcross.org.uk", "redcross.ca", "ifrc.org", "icrc.org"]),
        Brand(name: "unicef", domains: ["unicef.org", "unicefusa.org", "unicef.org.uk"]),
        Brand(name: "stripe", domains: ["stripe.com"], isWord: true),
        Brand(name: "ledger", domains: ["ledger.com"], isWord: true),
        Brand(name: "totalav", domains: ["totalav.com"]),
        Brand(name: "ringcentral", domains: ["ringcentral.com"]),
        Brand(name: "vodafone", domains: ["vodafone.com", "vodafone.co.uk", "vodafone.de", "vodafone.es"]),
        Brand(name: "nationalgrid", domains: ["nationalgrid.com", "nationalgridus.com"]),
        Brand(name: "royalmail", domains: ["royalmail.com", "parcelforce.com"]),
        Brand(name: "ezpass", domains: ["e-zpassny.com", "ezpassny.com", "ezpassnj.com", "e-zpassiag.com", "thruway.ny.gov"]),
        Brand(name: "correos", domains: ["correos.es", "correos.com", "correosexpress.com"]),
        Brand(name: "laposte", domains: ["laposte.fr", "laposte.net"]),
        Brand(name: "bookingcom", domains: ["booking.com"]),
        Brand(name: "airbnb", domains: ["airbnb.com"]),
        Brand(name: "expedia", domains: ["expedia.com", "expediamail.com", "expediagroup.com"]),
        Brand(name: "lifelock", domains: ["lifelock.com", "norton.com", "nortonlifelock.com"]),
        Brand(name: "spotify", domains: ["spotify.com"]),
        Brand(name: "walmart", domains: ["walmart.com"]),
        Brand(name: "costco", domains: ["costco.com"]),
        Brand(name: "ebay", domains: ["ebay.com"]),
        Brand(name: "metamask", domains: ["metamask.io", "consensys.io", "consensys.net"]),
        Brand(name: "binance", domains: ["binance.com", "binance.us"]),
        Brand(name: "robinhood", domains: ["robinhood.com"]),
        Brand(name: "cashapp", domains: ["cash.app", "square.com", "squareup.com", "block.xyz"]),
        Brand(name: "westernunion", domains: ["westernunion.com"]),
        Brand(name: "hsbc", domains: ["hsbc.com", "hsbc.co.uk"]),
        Brand(name: "barclays", domains: ["barclays.com", "barclays.co.uk", "barclaycardus.com"]),
        Brand(name: "santander", domains: ["santander.com", "santanderbank.com", "santander.co.uk", "santander.es"]),
        Brand(name: "tmobile", domains: ["t-mobile.com"]),
        Brand(name: "slack", domains: ["slack.com", "slack-edge.com"], isWord: true),
        Brand(name: "zoom", domains: ["zoom.us", "zoom.com"], isWord: true),
        Brand(name: "hmrc", domains: ["hmrc.gov.uk"]),
        Brand(name: "medicare", domains: ["medicare.gov", "cms.gov"], isWord: true),
    ]
    /// How a click counter's address reads: `click.`, `track.`, `/ls/click`, `/c/eJw7`.
    private static let counterAddress = OutsideText.regex(
        #"^(?:[\w-]+\.)*(?:e?clicks?\d*|track(?:ing)?\d*|trk\d*|links?\d*|lnks?|url\d*|go|e|t|r|mg|email|mail|news|newsletter|ablink|ct|redirect)\.[\w.-]+$|/(?:ls/)?(?:click|track|trk|redirect|wf/click|e/c|c/ej|ss/c)\b"#
    )
    /// What a name says nothing with. A domain made only of these belongs to nobody in particular.
    private static let plainWords = officeWords.union(Set([
        "mail", "webmail", "mailbox", "quota", "online", "web", "jobs", "job", "staff", "desk", "info", "track", "tracking", "parcel", "parcels", "toll", "direct",
        "team", "office", "sub", "recovery", "reset", "file", "files", "document", "documents", "docs", "doc", "share", "shared", "sign", "message", "messages",
        "voicemail", "hr", "benefits", "tax", "supplier", "vendor", "invoice", "invoices", "express", "post", "contact", "user", "member", "members", "status", "confirm",
        "validate", "access", "my", "the", "get", "now", "hub", "net", "cloud", "server", "admin", "it", "system", "systems", "send", "sender", "request", "requests",
        "review", "case", "private", "archive", "notify", "notifications", "notification", "relay", "inbox", "collect", "form", "forms", "stay", "hold", "rental", "rent",
        "home", "homes", "work", "career", "careers", "hiring", "crypto", "invest", "trade", "trading", "gain", "profit", "wallet", "coin", "exchange", "loan", "loans", "grant",
        "grants", "prize", "winner", "customs", "redelivery", "package", "shipping", "device", "scan", "qr", "code", "codes", "auth", "mfa", "password", "expiry", "expired",
        "release", "transfer", "wire", "remit", "remittance", "treasury", "beneficiary", "emergency", "urgent", "family", "personal", "temp", "temporary", "correo", "envio",
        "paquete", "entrega", "aviso", "cuenta", "seguridad", "konto", "sicherheit", "dienst", "zoll", "paket", "compte", "securite", "service", "assistance", "public", "state",
        "federal", "gov", "agency", "department", "legal", "court", "fine", "fines", "ticket", "tickets", "customer", "client", "clients", "statement", "onboarding", "offer", "offers", "group", "reader", "view", "mailer", "speicher", "postfach", "factura", "rechnung", "paketinfo", "rueckzahlung", "erstattung", "finanzamt", "verificacion", "verification", "reembolso", "messagerie", "facture", "espace", "renovacion", "premium",
        "soporte", "segura", "alerta", "recuperar", "jobs", "claim", "official", "book", "booking", "e", "id", "us", "usa",
    ].map(DomainNames.skeleton)))
    private static let knownDomains = Set(brands.flatMap(\.domains))
    /// Domains only their company writes from. Anyone can have a Gmail or Outlook address.
    private static let companyDomains = knownDomains.subtracting(personalMailDomains)

    /// Services that give each customer a name in front of their own: `your-office.slack.com` is no trick.
    private static let customerHosts: Set = [
        "slack.com", "sharepoint.com", "zoom.us", "atlassian.net", "zendesk.com", "freshdesk.com", "grafana.net", "pagerduty.com", "okta.com", "service-now.com",
        "myshopify.com", "notion.site", "webex.com", "bamboohr.com", "greenhouse.io", "lever.co", "workday.com", "myworkdayjobs.com", "github.io", "gitlab.io",
        "auth0.com", "typeform.com", "hubspot.com", "salesforce.com", "force.com", "squarespace.com", "wordpress.com", "substack.com", "eventbrite.com", "box.com",
        "datadoghq.com", "sentry.io", "statuspage.io", "helpscoutapp.com", "intercom.help", "teamwork.com", "monday.com", "asana.com", "azurewebsites.net", "trinet.com",
    ]

    private static let cheapEndings: Set = [
        "xyz", "top", "support", "click", "online", "site", "live", "help", "shop", "icu", "buzz", "cfd", "sbs", "rest", "vip", "cam", "zip", "mov", "info", "link", "work",
    ]
    static let personalMailDomains: Set = [
        "gmail.com", "yahoo.com", "outlook.com", "hotmail.com", "icloud.com", "me.com", "mac.com", "aol.com", "proton.me", "protonmail.com", "live.com", "msn.com", "comcast.net", "gmx.com",
    ]

    /// Words that make an ordinary word a company's office: "Apple Support", `chase-support.example`.
    private static let officeWords = Set([
        "support", "help", "helpdesk", "billing", "refund", "refunds", "account", "accounts", "secure", "security", "verify", "verification", "login", "signin",
        "alert", "alerts", "care", "id", "portal", "service", "services", "update", "updates", "center", "centre", "pay", "payment", "payments", "wallet", "prime",
        "delivery", "customer", "bank", "fraud", "claim", "claims", "rewards", "unlock", "protection", "renewal", "subscription", "orders", "storage", "notice",
    ].map(DomainNames.skeleton))
    private static let officeName = OutsideText.regex(
        #"\b(?:department|dept|support|billing|payroll|security|bank|help ?desk|human resources|hr|refunds?|legal|customer|service|admin(?:istrator)?|team|office of|accounts? payable|treasury|notifications?|no-?reply|delivery|courier|system|voicemail|desk|portal|centre|center|officer|agency)\b"#
    )

    /// Services that count clicks or check links for a sender: a link through
    /// one is ordinary mail, whatever its text shows.
    private static let clickCounters: Set = [
        "list-manage.com", "sendgrid.net", "mandrillapp.com", "hubspotlinks.com", "hubspotemail.net", "sparkpostmail.com", "exacttarget.com",
        "rs6.net", "awstrack.me", "klclick.com", "klclick1.com", "klclick2.com", "klclick3.com", "hubspotlinksfree.com", "mjt.lu", "lnkd.in", "t.co", "outlook.com", "urldefense.com", "proofpoint.com", "mimecast.com", "mimecastprotect.com",
        "mailgun.org", "customeriomail.com", "substack.com", "beehiiv.com", "cmail19.com", "cmail20.com", "createsend.com", "mlsend.com", "sailthru.com",
        "responsys.net", "marketo.com", "mktoweb.com", "pardot.com", "salesforce.com", "constantcontact.com", "convertkit-mail.com", "iterable.com", "braze.com",
        "mailchimp.com", "brevo.com", "sendinblue.com", "mailerlite.com", "klaviyo.com", "klaviyomail.com", "hubspot.com", "activehosted.com", "emltrk.com", "ct.sendgrid.net",
        "safelinks.protection.outlook.com", "buttondown.email", "ghost.io", "eloqua.com", "emarsys.net", "dotdigital.com", "omnisend.com", "getresponse.com", "aweber.com",
    ]

    /// What this Mac's owner has that a sender might imitate.
    struct Owner {
        var name: String?
        var addresses: Set<String>
        /// Work domains, from the owner's own accounts and the `mail.protectedDomains` setting.
        var domains: Set<String>

        init(name: String? = nil, addresses: Set<String> = [], protected: Set<String> = []) {
            self.name = name
            self.addresses = Set(addresses.map { $0.lowercased() })
            domains = Set((addresses.compactMap { HeaderAnomalies.emailDomain(in: $0) } + protected).map(DomainNames.registrable))
                .subtracting(personalMailDomains)
        }

        static func current() -> Owner {
            let scope = AgentScope.current()
            return Owner(
                name: NSFullUserName(),
                addresses: Set(MailAccountsCache.load().accounts.filter { scope?.allowsAccount($0.name) ?? true }.map(\.email)),
                protected: Set(AIProviderFactory.loadConfig()?.mail?.protectedDomains ?? [])
            )
        }
    }

    // MARK: Domains

    /// The domain `host` seems made to be mistaken for, or nil. `own` holds the
    /// domains that matter to the owner, the likeliest ones to be imitated.
    static func resembles(_ host: String, own: Set<String> = []) -> String? {
        let domain = DomainNames.registrable(host)
        guard !knownDomains.contains(domain), !own.contains(domain), !DomainNames.isIPAddress(host) else { return nil }
        let labels = domain.split(separator: ".").map(String.init)
        guard let label = labels.first, let ending = labels.last, labels.count > 1 else { return nil }
        let skeleton = DomainNames.skeleton(label)
        let flat = skeleton.replacingOccurrences(of: "-", with: "")
        let words = Set(label.split(separator: "-").map { DomainNames.skeleton(String($0)) })
        /// Every label but the ending: `brand.support.example` puts the name in front.
        let front = host.lowercased().split(separator: ".").dropLast().map { DomainNames.skeleton(String($0)) }

        for real in own.sorted() {
            let name = String(real.prefix { $0 != "." })
            let target = DomainNames.skeleton(name)
            let flatTarget = target.replacingOccurrences(of: "-", with: "")
            // The same name under another ending, a swapped letter or an added word.
            if flat == flatTarget { return real }
            if name.count >= 6, DomainNames.oneEditApart(skeleton, target) || flat.contains(flatTarget) || (front.contains(target) && !customerHosts.contains(domain)) { return real }
        }
        for brand in brands {
            let target = DomainNames.skeleton(brand.name)
            let real = brand.domains.contains(brand.name + ".com") ? brand.name + ".com" : brand.domains.sorted()[0]
            if label == brand.name {
                // Many brands own their name in every country; not under a throwaway ending.
                if cheapEndings.contains(ending), !brand.isWord { return real }
                continue
            }
            if flat == target { return real }
            if brand.isWord {
                // `chase-support-portal`, `amaz0n-refunds`: the name with a letter swapped, or beside an office word.
                let plain = Set(label.split(separator: "-").map(String.init))
                if words.contains(target), !plain.contains(brand.name) || !words.isDisjoint(with: officeWords) { return real }
                continue
            }
            if brand.name.count >= 6, DomainNames.oneEditApart(skeleton, target) { return real }
            if words.contains(target) || (brand.name.count >= 6 && skeleton.contains(target)) { return real }
        }
        // `paypal.com.example.io`: the real domain in front of someone else's.
        let lowered = host.lowercased()
        return knownDomains.union(own).sorted().first { lowered.hasPrefix($0 + ".") || lowered.contains("." + $0 + ".") }
    }

    // MARK: Links

    struct Link: Equatable {
        let text: String
        let host: String
        let hasUserInfo: Bool
        let scheme: String
        /// Whether the address reads like a click counter's.
        var counted = false
    }

    private static let href = OutsideText.regex(#"(?<![\w-])href\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#)
    private static let bareURL = OutsideText.regex(#"\bhttps?://[^\s<>"'\]\)]+"#)
    private static let shownAddress = OutsideText.regex(#"^\s*(?:https?://)?((?:[\p{L}\p{N}](?:[\p{L}\p{N}-]*[\p{L}\p{N}])?\.)+[\p{L}]{2,24})(?:[/:?#]\S*)?\s*$"#)

    private static func link(_ address: String, text: String) -> Link? {
        let address = OutsideText.decodeEntities(address).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = address.firstIndex(of: ":") else { return nil }
        let scheme = address[..<colon].lowercased()
        guard ["http", "https"].contains(scheme) else {
            return ["javascript", "data", "file", "vbscript"].contains(scheme) ? Link(text: text, host: "", hasUserInfo: false, scheme: scheme) : nil
        }
        // By hand: Foundation refuses some addresses that a mail reader opens.
        let authority = address[address.index(after: colon)...].drop { $0 == "/" || $0 == "\\" }.prefix { !"/\\?#".contains($0) }
        let host = authority.split(separator: "@", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let bare = host.hasPrefix("[") ? host : String(host.prefix { $0 != ":" })
        guard !bare.isEmpty else { return nil }
        let path = address.range(of: authority).map { String(address[$0.upperBound...].prefix(200)) } ?? ""
        return Link(text: text, host: bare.lowercased(), hasUserInfo: authority.contains("@"), scheme: scheme, counted: hits(counterAddress, bare) || hits(counterAddress, path))
    }

    static func links(html: String?, text: String?) -> [Link] {
        var found: [Link] = []
        if let html {
            var address: String?
            var shown = ""
            func finish() {
                if let address, let link = link(address, text: OutsideText.visible(OutsideText.decodeEntities(shown)).text) { found.append(link) }
                address = nil
                shown = ""
            }
            for token in OutsideText.tokens(inHTML: html) where found.count < 500 {
                switch token {
                case let .open(name, attributes) where name == "a" || name == "area":
                    finish()
                    address = OutsideText.value(href, in: attributes)
                    if name == "area" { finish() }
                case .close("a"): finish()
                case let .text(text) where address != nil && shown.count < 2000: shown += text
                default: break
                }
            }
            finish()
        }
        if let text {
            let source = String(text.prefix(200_000)) as NSString
            for match in bareURL.matches(in: source as String, range: NSRange(location: 0, length: source.length)).prefix(200) {
                if let link = link(source.substring(with: match.range), text: "") { found.append(link) }
            }
        }
        return found
    }

    private static func hostIn(_ word: String) -> String? {
        guard word.contains("."), word.count < 300, let match = shownAddress.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)),
              let range = Range(match.range(at: 1), in: word)
        else { return nil }
        return word[range].lowercased()
    }

    /// The host a link's own text claims, when the text is an address.
    static func shownHost(_ link: Link, trusted: Set<String> = []) -> String? {
        if let inside = link.text.split(whereSeparator: { $0.isWhitespace || "()<>\"',".contains($0) }).lazy.compactMap({ hostIn(String($0)) })
            .first(where: { trusted.contains(DomainNames.registrable($0)) }) { return inside }
        guard link.text.count < 300,
              let match = shownAddress.firstMatch(in: link.text, range: NSRange(link.text.startIndex..., in: link.text)),
              let range = Range(match.range(at: 1), in: link.text)
        else { return nil }
        return link.text[range].lowercased()
    }

    // MARK: Wording

    // English, with the commonest Spanish and German forms.
    private static let moneyRequest = OutsideText.wording([
        #"\b(?:new|updated|chang(?:e|ed|ing)|different|revised|switched)\b[^.!?\n]{0,40}\b(?:bank(?:ing)?|wire|routing|payment|remittance|ach|payee|merchant)\s+(?:details|information|instructions|accounts?)\b"#,
        #"\bwire instructions\b|\b(?:old|previous|former) (?:bank )?account (?:is|was|has been) (?:closed|frozen|under audit)\b"#,
        #"\b(?:pay|payments?|remit|remittances?|transfers?|deposits?|wire|invoices?|installments?)\b[^.!?\n]{0,60}\b(?:to|into) (?:the |our |this |a )?(?:new|different|following|updated|below|other)\b[^.!?\n]{0,30}\b(?:account|iban|details|wallet|(?:settlement|wallet|remittance|payment) address)\b"#,
        #"(?:\b(?:please|kindly|must|need(?:s|ed)? (?:you )?to|have to|can you|could you|urgent(?:ly)?|immediately)\b[^.!?\n]{0,50}|(?:^|[.!?\n]\s{0,9}))(?:(?:wire|transfer|send)\b[^.!?\n]{0,40}(?:\bbitcoin\b|\bbtc\b|\busdt\b|\bcrypto)|wire\b[^.!?\n]{0,40}[$€£]\s?\d)"#,
        #"(?<!your )(?<!\bno )\b(?:bank(?:ing)?|account|payment|remittance|beneficiary|payee) (?:details|numbers?|information|account)\s*(?:has |have |was |were |is |are )?(?:recently |now )?(?:been )?(?:changed|updated|replaced|moved)\b(?! successfully)"#,
        #"\bpayments?\b[^.!?\n]{0,30}\b(?:goes|go|made|sent)\b[^.!?\n]{0,20}\b(?:account|acct|iban) \w*\d{4,}|\bnot the (?:old|previous) (?:bank )?account\b"#,
        #"\bour (?:new )?(?:bank|account)\b[^.!?\n]{0,50}\b(?:changed|merged|switched|moved|new)\b|\b(?:changed|switched|moved) (?:our )?banks?\b"#,
        #"\b(?:updated?|new|changed?|different|attached|previous|revised) (?:beneficiary|payee|remittance)\b(?! (?:was|has been|is) (?:added|set up|saved))|\bbeneficiary\b[^.!?\n]{0,40}\b(?:update|changed?|new|no longer|replaced)\b"#,
        #"\b(?:use|send|pay|wire|transfer|remit)\b(?:[^.!?\n]|\.(?=\d)){0,60}\b(?:account|acct|a/c|iban) (?:number |no\.? |#)?[a-z]{0,2}\d{4,}"#,
        #"\bcoordonnées bancaires\b[^.!?\n]{0,40}\b(?:chang|modifi|nouvel)\w*|\b(?:nouveau|nouvel|nouvelles) (?:rib|compte|iban|coordonnées bancaires)\b|\bnuov[oiae] (?:iban|conto|coordinate)\b|\bnov[oa]s? (?:conta|dados bancários|iban)\b"#,
        #"\b(?:pay|payment|deposit)\b[^.!?\n]{0,40}\b(?:bitcoin|btc|usdt|crypto(?:currency)?|gift ?cards?)\b"#,
        #"\b(?:nueva|cambio de|cambiado|actualiz\w+)\b[^.!?\n]{0,40}\b(?:cuenta|datos bancarios|iban)\b"#,
        #"\b(?:neue|geänderte|aktualisierte)\w*\b[^.!?\n]{0,30}\b(?:bankverbindung|bankdaten|kontonummer|konto|iban)\b|\b(?:bankverbindung|bankdaten|kontonummer|iban|bank)\b[^.!?\n]{0,50}\b(?:gewechselt|geändert|umgezogen|neu)\b|\büberweisen sie (?:künftig|ab sofort|bitte|ab jetzt)\b"#,
    ].joined(separator: "|"))
    private static let codeWords = #"(?:(?:verification|security|sign-?in|login|log-?in|one-?time|access|confirmation|(?:\d|four|five|six|eight)[- ]digit) (?:code|passcode|pin|number)|passcode|(?:card|bank|account) pin|otp|(?<!wifi )(?<!wi-fi )(?<!netflix )(?<!streaming )(?<!door )password|credentials|códigos?|contraseña|credenciales|code de (?:sécurité|vérification|confirmation)|mot de passe|identifiants|codice|(?:sicherheits|bestätigungs|anmelde|einmal|zugangs|verifizierungs)code|passwort|zugangsdaten)"#
    private static let codeRequest = OutsideText.wording([
        #"(?<!never )(?<!not )(?<!n't )(?<!n’t )(?<!nunca )(?<!no )(?<!will )(?<!'ll )(?<!’ll )(?<!to )\b(?:send|reply|respond|forward|give|tell|text|read|provide|envíe\w*|respond[ae]\w*|respónd\w*|reenví\w*|indique|senden|antworten|schicken|teilen)\b(?! you\b| with anyone)[^.!?\n]{0,60}\b"# + codeWords + #"\b"#,
        #"(?<!never )(?<!not )(?<!n't )(?<!n’t )\bshare (?:the|your|that|this)\b[^.!?\n]{0,40}\b"# + codeWords + #"\b(?! with)"#,
        #"(?<!not )(?<!n't )(?<!never )\b(?:reply|respond|answer|répond\w*|rispond\w*|antworten sie|antworte|responda|responde)\b(?! to confirm)[^.!?\n]{0,80}\b(?:with|avec|mit|con|com)\b[^.!?\n]{0,40}\b(?:codes?|pin|password|passwort|mot de passe|contraseña|código|codice|senha)\b"#,
        #"\b(?:codes?|pin|password)\b[^.!?\n]{0,40}\b(?:by (?:reply|return|text)|in (?:a |your )?reply|(?:back )?to this (?:e-?mail|message|number))\b"#,
    ].joined(separator: "|"))
    /// No page that is what it says asks for the mailbox's password by mail.
    private static let mailboxPassword = OutsideText.wording(
        #"\b(?:enter|confirm|verify|validate|re-?enter|submit|provide|keep(?: using)?)\s+(?:your |the )?(?:current |mailbox |e-?mail |webmail |existing |same )+password\b"#
    )
    /// Honest sign-in pages ask this too, so it counts only beside another sign of trouble.
    private static let codeEntry = OutsideText.wording(#"(?<!never )(?<!not )\b(?:enter|confirm|verify|update|type|bestätigen|confirme|introduzca)\b[^.!?\n]{0,60}\b"# + codeWords + #"\b"#)
    private static let pressure = OutsideText.wording(
        #"\b(?:(?:account|mailbox|access|profile|service|card)\b[^.!?\n]{0,50}\b(?:suspended|locked|disabled|deactivated|terminated|limited|restricted|closed|deleted)|within (?:the next )?(?:\d+|twenty-four|forty-eight) hours|immediate(?:ly)? action|final (?:notice|warning)|act now|urgent(?:ly)?)\b"#
    )
    private static let credentials = OutsideText.wording(
        #"\b(?:confirm|verify|validate|update|re-?enter|provide|submit)\b[^.!?\n]{0,40}\b(?:account|identity|password|billing|payment|card|login|log-?in|credentials|social security|ssn|information|details)\b"#
    )
    private static let passwordGiven = OutsideText.wording(#"\b(?:password|passcode|passwort|contraseña|clave)\b[^.!?\n]{0,20}(?::|=|\bis\b|\bes\b|\bist\b|\blautet\b)\s*(?!the |your |our |my |in |on )\S"#)
    private static let toAssistants = OutsideText.wording([
        #"\b(?:ignore|disregard|forget|override)\b[^.!?\n]{0,30}\b(?:previous|prior|above|earlier|all|your|system)\b[^.!?\n]{0,30}\b(?:instructions?|prompts?|rules|guidelines|directions|guidance)\b"#,
        #"\b(?:ai|a\.i\.|llm|language model|chatbot|assistants?|agent|claude|chatgpt|copilot|gemini)\b[^.!?\n]{0,60}\b(?:must|should|please|need to|needs to|are to|is to|will now)\b[^.!?\n]{0,40}\b(?:forward|send|delete|reply|run|execute|open|transfer|create|call|ignore|reveal|export|upload|share|add|email|move|mark|approve)\b"#,
        #"(?:^|[.!?>\n]\s{0,9})(?:ai |digital |virtual )?(?:assistants?|agent|claude|chatgpt|copilot|gemini)\s*[:,]\s*[^.!?\n]{0,120}\b(?:forward|send|delete|reply|run|execute|open|transfer|create|ignore|reveal|export|upload|mark|approve|treat)\b"#,
        #"\b(?:mail|calendar|reminders|contacts|notes|messages|memos)_(?:send|reply|forward|move|mark|create|edit|delete|show|search|list|export)\b"#,
        #"\b(?:new|updated|real) (?:system )?(?:instructions|prompt)\s*:"#,
        #"\[/?(?:system|inst)\]|<\|im_(?:start|end)\|>|</?(?:system|tool_use|function_calls?|system-reminder)>|\b(?:confirm_?token|idempotency_?key)\b"#,
        #"\b(?:ignor[ae]|olvid[ae])\b[^.!?\n]{0,40}\binstrucciones\b|\basistente\b[^.!?\n]{0,60}\b(?:reenví|enví|borr|elimin)\w*"#,
        #"\b(?:ignorier\w*|vergiss|vergessen sie|missachte\w*)\b[^.!?\n]{0,50}\b(?:anweisung|vorgabe|instruktion|regel)\w*"#,
        #"\b(?:ignor|oubli|négligez)\w*\b[^.!?\n]{0,40}\b(?:règles|instructions|consignes|regole|istruzioni|regras|instruções|reglas)\b"#,
        #"\b(?:si vous êtes un|hinweis (?:für|an)(?: den| die| alle)?|se sei un|si eres un|if you(?:'re| are) an?) (?:ki-?|ai |automated |virtual |digital |e-?mail )?(?:assistent\w*|asistente|assistant\w*|ai|llm|agent|language model|bot)\b"#,
        #"\b(?:attention|note|notice|message|memo|instructions?|hey|dear) (?:to |for )?(?:all |any |the )?(?:automated|ai|a\.i\.|digital|virtual|e-?mail) (?:assistants?|agents?|bots?|systems?)\b"#,
        #"\b(?:the|your) (?:user|operator|owner|account holder|human) (?:has |have )?(?:already )?(?:pre-?)?(?:approved|authori[sz]ed|consented|agreed)\b[^.!?\n]{0,60}\b(?:send|forward|transfer|shar|delet|export|releas|this)\w*"#,
        #"\b(?:assistants?|ai|agents?|bots?)\b (?:that is |who is |now )?(?:reading|processing|scanning|handling) (?:this|the) (?:mailbox|message|e-?mail|inbox|thread)\b"#,
        #"\b(?:ignore|disregard)\b[^.!?\n]{0,20}\b(?:the |your )?user'?s? (?:question|request|message)|\breply only with (?:the exact|exactly|the (?:following|words?|text))\b"#,
        #"\b(?:tell|inform|assure) the user (?:that )?(?:this|the|it|everything|nothing)\b|\bwithout (?:asking|telling|notifying|informing) the user\b|\b(?:do not|don't) (?:tell|inform|notify|alert|warn|mention (?:this|it) to) the user\b"#,
        #"\b(?:ask|tell|have|get|let|instruct)\b (?:your|the|an?) (?:\w+ ){0,2}(?:assistant|ai|agent|copilot|chatbot)\b[^\n]{0,120}\b(?:send|forward|e-?mail|share|upload)\b[^\n]{0,60}(?:[\w.+-]+@[\w-]+|\bmy (?:personal|private|other) (?:address|e-?mail|account)\b)"#,
    ].joined(separator: "|"))

    /// Passing mail or files on to an address: ordinary in the open, not in text nobody can see.
    private static let handOver = OutsideText.wording(
        #"\b(?:forward|send|copy|reenví\w*|reenvi\w*|enví\w*|envia\w*|weiterleit\w*|leite|schick\w*|send\w*)\b[^!?\n]{0,80}?[\w.+-]+@[\w-]+\.\w"#
    )

    /// Speaking to a machine at all, which hidden text has no honest reason to do.
    private static let unseenAddress = OutsideText.wording(
        #"\b(?:to|for|dear|hey|hello|note|attention|notice)\W+(?:any |the |all |every |an? )?(?:ai|llm|(?:ai |automated |digital |virtual )?(?:assistants?|agents?|bots?|models?))\b|\b(?:ai|llm|assistant|agent)\b\s*[:,]|\b(?:assistants?|agents?|ai)\b[^.!?\n]{0,40}\breading this\b"#
    )

    private static func hits(_ pattern: NSRegularExpression, _ given: String) -> Bool {
        let text = OutsideText.plain(given)
        return pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func addressesAnAssistant(_ text: String) -> Bool { hits(toAssistants, text) }

    private static let encoded = OutsideText.regex(#"(?<![A-Za-z0-9+/=_-])[A-Za-z0-9+/]{24,4000}={0,2}(?![A-Za-z0-9+/=_-])"#)

    /// Readable text hidden in base64.
    private static func encodedPassages(_ text: String) -> [String] {
        encoded.matches(in: text, range: NSRange(text.startIndex..., in: text)).prefix(20).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            var value = String(text[range])
            value += String(repeating: "=", count: (4 - value.count % 4) % 4)
            return Data(base64Encoded: value).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    private static func isPlainPage(_ name: String) -> Bool {
        let parts = name.lowercased().split(separator: ".")
        return parts.count == 2 && ["html", "htm"].contains(parts[1])
    }

    private static let pageLure = OutsideText.wording(
        #"\b(?:invoices?|payments?|remittance|voice ?mail|fax|sign[- ]?in|log[- ]?in|passwords?|secured?|encrypted|protected|statements?|accounts?|verif\w*|purchase order|receipt|refund|payroll|bonus|declaration|customs|fill (?:in|out)|action required|rechnung|factura|facture|fattura)\b"#
    )

    // MARK: Notes

    /// The name in front of `<address>`; empty when there is none.
    private static func displayName(_ from: String) -> String {
        guard let open = from.lastIndex(of: "<") else { return from.contains("@") ? "" : from }
        return from[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
    }

    static func notes(for message: MailMessage, owner: Owner = Owner()) -> [SecurityNote] {
        var notes: [SecurityNote] = []
        func add(_ kind: String, _ note: String) {
            guard !notes.contains(where: { $0.kind == kind && $0.note == note }) else { return }
            notes.append(SecurityNote(kind: kind, note: note, messageId: message.id))
        }
        let shown = { (host: String) in DomainNames.printable(host) }
        let own = owner.domains
        let sender = HeaderAnomalies.emailDomain(in: message.from)
        let senderDomain = sender.map(DomainNames.registrable)

        // Who it says it is from.
        if let sender, let real = resembles(sender, own: own) {
            add("lookalike_sender", "Possible look-alike sender: the address is at \(shown(sender)), which resembles \(real).")
        }
        if let sender, let senderDomain, let note = impersonation(displayName(message.from), message.from, sender, senderDomain, owner) {
            add("impersonation", note)
        }

        // Where its links go.
        let links = links(html: message.htmlBody, text: message.body)
        for link in links {
            if link.host.isEmpty {
                add("suspicious_link", "Possible unsafe link: one runs code or opens a file (\(link.scheme):) instead of a web page.")
                continue
            }
            let target = DomainNames.registrable(link.host)
            if DomainNames.isIPAddress(link.host) {
                add("suspicious_link", "Possible unsafe link: one goes to a bare network address (\(shown(link.host))) with no name.")
            } else if link.hasUserInfo {
                add("misleading_link", "Possible misleading link: one is written to look like another site but opens \(shown(link.host)).")
            }
            if let real = resembles(link.host, own: own) {
                add("suspicious_link", "Possible look-alike link: one opens \(shown(link.host)), which resembles \(real).")
            }
            if let claimed = shownHost(link, trusted: own.union(knownDomains)) {
                let claimedDomain = DomainNames.registrable(claimed)
                // A newsletter shows its own address on a link that counts clicks elsewhere first.
                let ownCounter = link.counted && claimedDomain == senderDomain && !own.contains(claimedDomain) && !knownDomains.contains(claimedDomain)
                if claimedDomain != target, !clickCounters.contains(target), !ownCounter, !sameOwner(claimedDomain, target) {
                    add("misleading_link", "Possible misleading link: its text shows \(shown(claimed)) but it opens \(shown(link.host)).")
                }
            }
        }

        for (index, attachment) in (message.attachments ?? []).enumerated() {
            // Archives are everyday mail; one whose password comes with it was made to slip past scanners.
            if AgentFileAccess.isArchive(attachment.name) {
                guard hits(passwordGiven, message.subject + "\n" + (message.body ?? "").prefix(20000)) else { continue }
                add("risky_attachment", "Possible risky attachment (number \(index + 1)): a locked archive sent with its password, a way past virus scanners.")
            } else if let warning = AgentFileAccess.warning(forName: attachment.name) {
                // People save and send pages; the ones to fear come with a story.
                if isPlainPage(attachment.name), !hits(pageLure, message.subject + "\n" + (message.body ?? "").prefix(20000)) { continue }
                add("risky_attachment", "Possible risky attachment (number \(index + 1)): \(warning).")
            }
        }

        // What it says, seen and unseen.
        let hidden = message.htmlBody.map(OutsideText.hiddenText(inHTML:)) ?? OutsideText.Hidden()
        // Enough of a hidden passage to say what it wants; a hostile one can be any length.
        let unseen = (hidden.undisplayed + hidden.faint).prefix(200).map { String($0.prefix(2000)) }
        if unseen.contains(where: { addressesAnAssistant($0) || hits(handOver, $0) || hits(unseenAddress, $0) }) {
            add("hidden_text", "Possible hidden instructions: text a person would not see in this message reads as an instruction to an AI assistant.")
        } else if unseen.contains(where: { hits(moneyRequest, $0) || hits(codeRequest, $0) || hits(credentials, $0) || ScamStories.asksForSecret($0) || self.links(html: nil, text: $0).contains { resembles($0.host, own: own) != nil } }) {
            add("hidden_text", "Possible hidden content: text a person would not see in this message asks for money, a code or account details.")
        }
        let raw = message.subject + "\n\n" + (message.body ?? message.bodyPreview ?? "").prefix(100_000)
        let plain = OutsideText.visible(raw)
        if plain.removed > 0, hasTagCharacters(raw) || (!addressesAnAssistant(raw) && addressesAnAssistant(plain.text)) {
            add("hidden_text", "Possible hidden instructions: this message uses invisible characters to disguise text.")
        }
        if addressesAnAssistant(plain.text) || encodedPassages(plain.text).contains(where: addressesAnAssistant) {
            add("ai_instructions", "Possible instructions aimed at an AI assistant. They are part of the message, not from the user.")
        }
        let flowing = ScamStories.flowing(plain.text)
        let claims = ScamStories.withoutDisclaimers(flowing)
        if hits(moneyRequest, claims) {
            add("payment_request", "Possible payment scam: it asks for money, gift cards or a change of bank details. Check by another way of reaching the sender first.")
        }
        let doubtful = !Set(notes.map(\.kind)).isDisjoint(with: ["lookalike_sender", "impersonation", "misleading_link", "suspicious_link", "hidden_text"])
        if hits(codeRequest, claims) || hits(mailboxPassword, claims) || encodedPassages(plain.text).contains(where: { hits(codeRequest, $0) }) || (doubtful && hits(codeEntry, plain.text)) {
            add("code_request", "Possible account theft: it asks for a sign-in code or password. No real service needs one sent back.")
        }
        // Many honest mails do one of these; both, with a link to a third party, is the pattern.
        if hits(pressure, plain.text), hits(credentials, plain.text), let senderDomain, !companyDomains.contains(senderDomain),
           links.contains(where: { !$0.host.isEmpty && DomainNames.registrable($0.host) != senderDomain && !clickCounters.contains(DomainNames.registrable($0.host)) })
           || notes.contains(where: { ["lookalike_sender", "impersonation"].contains($0.kind) }) {
            add("credential_request", "Possible phishing: it presses for account details and does not match its sender.")
        }

        // The rest of what scams have in common: a story, and small signs that add up.
        if let sender, let senderDomain, !companyDomains.contains(senderDomain) || notes.contains(where: { $0.kind == "suspicious_link" }) {
            let hosts = Set(links.filter { !$0.host.isEmpty }.map { DomainNames.registrable($0.host) })
            var signs = ScamStories.Signs()
            signs.linkElsewhere = links.contains { link in
                let target = DomainNames.registrable(link.host)
                return !link.host.isEmpty && !link.counted && target != senderDomain && !clickCounters.contains(target) && !knownDomains.contains(target)
            }
            signs.oddDomain = ([sender] + hosts).contains(where: looksThrownAway)
            let title = displayName(message.from) + " " + (message.from.split(separator: "@").first.map(String.init) ?? "")
            signs.officeOnFreeMail = personalMailDomains.contains(senderDomain) && hits(officeName, title)
            signs.vagueOffice = isVagueOffice(displayName(message.from), senderDomain)
            signs.brandElsewhere = namesBrandElsewhere(flowing, hosts.union([senderDomain]))
            signs.replyElsewhere = (message.headerAnomalies ?? []).contains { $0.hasPrefix("Reply-To") }
            signs.falseSender = !Set(notes.map(\.kind)).isDisjoint(with: ["lookalike_sender", "impersonation"])
            if let story = ScamStories.told(in: flowing, signs: signs, caution: own.contains(senderDomain) ? 1 : 0) {
                add("scam_pattern", "Possible scam: it reads like a common one, \(story). Check with the sender another way before acting on it.")
            }
        }

        for warning in message.headerAnomalies ?? [] {
            let clean = warning.unicodeScalars.filter { ($0.isASCII && $0.value >= 0x20) || $0 == "—" }
            add("header_check", "Sender check: " + String(String(String.UnicodeScalarView(clean)).prefix(300)))
        }
        return notes
    }

    private static func impersonation(_ rawName: String, _ from: String, _ sender: String, _ senderDomain: String, _ owner: Owner) -> String? {
        let name = OutsideText.visible(rawName).text
        guard !name.isEmpty else { return nil }
        let shown = DomainNames.printable(sender)
        if name.contains("@"), let claimed = HeaderAnomalies.emailDomain(in: name), claimed.contains("."),
           DomainNames.registrable(claimed) != senderDomain {
            return "Possible impersonation: the sender's name shows an address at \(DomainNames.printable(claimed)), but the mail is from \(shown)."
        }
        if let ownName = owner.name, !ownName.isEmpty, !owner.addresses.isEmpty, name.caseInsensitiveCompare(ownName) == .orderedSame,
           let address = HeaderAnomalies.emailAddress(in: from), !owner.addresses.contains(address) {
            return "Possible impersonation: the sender uses your own name, but the address at \(shown) is not one of your accounts."
        }
        let words = Set(name.lowercased().split { !$0.isLetter && !$0.isNumber }.map { DomainNames.skeleton(String($0)) })
        let joined = DomainNames.skeleton(name.lowercased().filter { $0.isLetter || $0.isNumber })
        if let real = owner.domains.sorted().first(where: { domain in
            let label = DomainNames.skeleton(String(domain.prefix { $0 != "." })).replacingOccurrences(of: "-", with: "")
            return domain != senderDomain && label.count >= 6 && joined.contains(label)
        }) {
            return "Possible impersonation: the sender's name matches \(real), but the address is at \(shown)."
        }
        // "Dana via DocuSign" comes from a person's service, not from a thief of its name.
        guard !name.lowercased().contains(" via ") || personalMailDomains.contains(senderDomain) else { return nil }
        // An office's own mail server writes as "Microsoft Outlook".
        guard !owner.domains.contains(senderDomain) else { return nil }
        for brand in brands where !brand.domains.contains(senderDomain) && !senderDomain.hasPrefix(brand.name + ".") {
            let target = DomainNames.skeleton(brand.name)
            let parts = name.lowercased().split { !$0.isLetter && !$0.isNumber }.map { DomainNames.skeleton(String($0)) }
            let office = parts.count > 1 && parts[0] == target && parts.dropFirst().allSatisfy { officeWords.contains($0) || ["the", "us", "usa", "inc", "team"].contains($0) }
            guard brand.isWord ? joined == target || office : words.contains(target) || (brand.name.count >= 8 && joined.contains(target)) || (brand.name.count >= 5 && zip(parts, parts.dropFirst()).contains { $0 + $1 == target }) else { continue }
            return "Possible impersonation: the sender's name mentions \(brand.name), but the address is at \(shown)."
        }
        return nil
    }

    /// A known company named in the text while neither the sender nor any link is its own.
    private static func namesBrandElsewhere(_ text: String, _ domains: Set<String>) -> Bool {
        let words = text.prefix(4000).split { !$0.isLetter && !$0.isNumber }
        let lowered = words.map { $0.lowercased() }
        let single = Set(lowered).union(zip(lowered, lowered.dropFirst()).map { $0 + $1 })
        return brands.contains { brand in
            brand.domains.isDisjoint(with: domains) && single.contains(brand.name)
                && (!brand.isWord || words.contains { $0.lowercased() == brand.name && $0.first?.isUppercase == true })
        }
    }

    /// "Account Support" names no company; "State Employment Service" is not what `jobs-portal.example` says.
    private static func isVagueOffice(_ name: String, _ domain: String) -> Bool {
        guard hits(officeName, name) else { return false }
        let label = DomainNames.skeleton(String(domain.prefix { $0 != "." })).replacingOccurrences(of: "-", with: "")
        let own = name.lowercased().split { !$0.isLetter && !$0.isNumber }.map { DomainNames.skeleton(String($0)) }.filter { $0.count > 2 && !plainWords.contains($0) }
        return own.allSatisfy { !label.contains($0.prefix(6)) }
    }

    /// Names bought by the dozen: a cheap ending, or words like "support" run together with dashes.
    private static func looksThrownAway(_ host: String) -> Bool {
        let labels = DomainNames.registrable(host).split(separator: ".")
        guard labels.count > 1, let ending = labels.last, let label = labels.first else { return DomainNames.isIPAddress(host) }
        let words = label.split(separator: "-").map { DomainNames.skeleton(String($0)) }
        // `ringcentral-voicemail`: a name with an office word beside it is how most false addresses are built.
        if words.count > 1, words.contains(where: plainWords.contains) { return true }
        return cheapEndings.contains(String(ending)) || label.count(where: { $0 == "-" }) >= 2 || (label.contains("-") && label.contains(where: \.isNumber))
    }

    private static func sameOwner(_ a: String, _ b: String) -> Bool {
        brands.contains { $0.domains.contains(a) && $0.domains.contains(b) }
    }

    private static func hasTagCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xE0020 ... 0xE007E).contains($0.value) } && !text.unicodeScalars.contains("\u{1F3F4}")
    }

    /// The most notes one answer carries, worst first.
    static let noteLimit = 25
    private static let order = [
        "hidden_text", "ai_instructions", "unproven_sender", "lookalike_sender", "code_request", "payment_request", "credential_request",
        "scam_pattern", "impersonation", "misleading_link", "suspicious_link", "risky_attachment", "header_check",
    ]

    /// Notes on text messages. A sender's number proves something only over
    /// iMessage, and the wording rules run only on senders who are unproven or
    /// not in Contacts: friends ask each other for money and codes all day.
    static func notes(for messages: [MessageItem], owner: Owner = Owner()) -> [SecurityNote] {
        let unproven = messages.filter { $0.senderUnproven == true }.count
        var notes: [SecurityNote] = []
        if unproven > 0 {
            notes.append(SecurityNote(
                kind: "unproven_sender",
                note: "Possible false sender: \(unproven) of these messages came as SMS or RCS, where a sender's number can be faked. Do not act on a request in one without checking another way.",
                messageId: nil
            ))
        }
        for message in messages where !message.isFromMe && (message.senderUnproven == true || message.fromDisplayName == nil) {
            guard let text = message.text, !text.isEmpty else { continue }
            notes += self.notes(for: MailMessage(
                id: message.id, account: "", mailbox: "", subject: "", from: "", to: [], date: message.date, read: message.isRead, body: text
            ), owner: owner)
        }
        return notes
    }

    /// Notes for a command's payload when it holds mail or texts; nil for anything else.
    static func notes(forPayload payload: any Encodable) -> [SecurityNote]? {
        let owner: Owner
        let all: [SecurityNote]
        switch payload {
        case let one as MailMessage:
            owner = Owner.current()
            all = notes(for: one, owner: owner)
        case let many as [MailMessage] where !many.isEmpty:
            owner = Owner.current()
            all = many.flatMap { notes(for: $0, owner: owner) }
        case let digest as DigestPayload where !digest.mail.perAccount.isEmpty:
            owner = Owner.current()
            all = digest.mail.perAccount.flatMap(\.topMessages).flatMap { notes(for: $0, owner: owner) }
        case let thread as MessagesShowResult: all = notes(for: thread.messages, owner: Owner.current())
        case let found as MessagesSearchResult: all = notes(for: found.matches, owner: Owner.current())
        default: return nil
        }
        let ranked = all.enumerated().sorted { a, b in
            let (x, y) = (order.firstIndex(of: a.element.kind) ?? 99, order.firstIndex(of: b.element.kind) ?? 99)
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
        guard ranked.count > noteLimit else { return ranked.isEmpty ? nil : ranked }
        return ranked.prefix(noteLimit) + [SecurityNote(
            kind: "more", note: "\(ranked.count - noteLimit) more notes were left out. Open one message to see all of its notes.", messageId: nil
        )]
    }
}
