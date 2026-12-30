import Foundation

/// The stories scams tell. Each needs a lure and an ask in the text, and then
/// enough weak signs (pressure, a link elsewhere, a free mail address for an
/// office) that together say more than any of them alone. Honest mail often has
/// one sign, so one never fires a story by itself.
enum ScamStories {
    struct Signs: Equatable {
        /// A link to a domain that is neither the sender's, a known company's nor a click counter.
        var linkElsewhere = false
        /// The sender or a link sits at a throwaway-looking name.
        var oddDomain = false
        /// An office or company writing from a free mail address.
        var officeOnFreeMail = false
        /// A known company is named, and neither the sender nor any link is its own.
        var brandElsewhere = false
        var replyElsewhere = false
        /// The sender's name is an office of nowhere, or of a company its address does not name.
        var vagueOffice = false
        /// The sender's own name or address already looks false.
        var falseSender = false

        /// A false sender is worth two of the others.
        var weight: Int {
            [linkElsewhere, oddDomain, officeOnFreeMail, brandElsewhere, replyElsewhere, vagueOffice].count(where: { $0 }) + (falseSender ? 2 : 0)
        }
    }

    private struct Story {
        let what: String
        let lure: NSRegularExpression
        let ask: NSRegularExpression
        /// How many signs it takes, from the text and around it.
        let needs: Int

        init(_ what: String, needs: Int, lure: [String], ask: [String]) {
            self.what = what
            self.needs = needs
            self.lure = OutsideText.wording(lure.joined(separator: "|"))
            self.ask = OutsideText.wording(ask.joined(separator: "|"))
        }
    }

    /// Up to `n` characters inside one sentence; the point in 1.50 or example.com does not end it.
    private static func gap(_ n: Int) -> String { #"(?:[^.!?\n]|\.(?=\w)){0,"# + String(n) + "}" }

    private static let pressure = OutsideText.wording([
        #"\burgent\w*\b|\bimmediate(?:ly)?\b|\bas soon as possible\b|\basap\b|\bright (?:away|now)\b|\bact (?:now|fast|quickly)\b"#,
        #"\bwithin (?:the next )?(?:\w+[- ])?(?:\d+|one|two|three|six|twelve|twenty-four|forty-eight|seventy-two) (?:business )?(?:hours?|minutes|days?)\b|\b\d+ hours\b"#,
        #"\b(?:before|by|until) (?:midnight|tonight|noon|today|tomorrow|(?:the )?(?:end|close) of (?:the )?(?:day|business)|\d{1,2} ?(?:am|pm))\b|\b(?:send|pay|reply|call|respond|act|sent|paid|done|need\w*|transfer|wire|need it|settle\w*)\b"# + gap(40) + #"\b(?:today|tonight)\b"#,
        #"\b(?:final|last) (?:notice|warning|reminder|chance|attempt)\b|\bexpires? (?:today|soon|tonight|in)\b"#,
        #"\bavoid\b"# + gap(40) + #"\b(?:suspension|penalt\w+|fees?|interruption|closure|legal|late|deactivation|loss|additional|further)\b"#,
        #"\b(?:will|may|shall) (?:be|lose|result|incur|face)\b"# + gap(40) + #"\b(?:returned|closed|suspended|deleted|lost|cancell?ed|charged|blocked|locked|disabled|terminated|arrest\w*|legal|penalt\w*|access)\b"#,
        #"\bbetween us\b|\bkeep (?:this|it) (?:\w+ )?(?:quiet|private|confidential|secret|discreet)\b|\b(?:do not|don't) (?:tell|mention|discuss|call|share this)\b|\bno (?:le |se lo )?(?:digas|cuentes|comentes)\b|\bsag (?:es )?(?:niemandem|papa|mama|bitte)\b|\bne (?:le )?dis (?:rien|pas)\b|\bruf (?:mich |bitte )*nicht an\b|\bnoch heute\b|\bheute\b"# + gap(20) + #"\b(?:überweis\w*|schick\w*)\b|\b(?:quietly|discreetly|discreet)\b"#,
        #"\b(?:sofort|dringend|umgehend|unverzüglich)\w*\b|\binnerhalb\b"# + gap(20) + #"\b(?:stunden|tagen)\b|\bletzte (?:mahnung|warnung)\b|\b(?:sonst|andernfalls)\b"#,
        #"\b[úu]ltimo aviso\b|\bpróxim\w+ \d+ horas\b|\bantes de que\b|\bhoy mismo\b|\bdernier (?:avis|rappel)\b|\baujourd'hui\b|\bultimo avviso\b|\boggi\b"#,
        #"\bimmédiat\w*|\b(?:sous|dans les) \d+ (?:heures|h|jours)\b|\burgente?s?\b|\binmediat\w*|\b(?:en|dentro de|antes de|entro)\b (?:las? )?\d+ (?:horas|h|días|ore|giorni)\b"#,
    ].joined(separator: "|"))
    private static let nameless = OutsideText.wording(
        #"\b(?:dear|hello|hi|attention:?|attn:?) (?:\w+ )?(?:customer|user|client|member|sir|madam|beneficiary|winner|taxpayer|recipient|account ?holder|card ?holder|email owner|friend)\b|\bsehr geehrter? (?:kunde|kundin|nutzer)|\bcher(?:e)? client|\bestimad[oa] (?:cliente|usuari[oa])|\bgentile cliente"#
    )
    /// Moving the talk to where nobody else sees it, or paying in ways nobody can take back.
    private static let offTheRecord = OutsideText.wording(
        #"\b(?:whats ?app|telegram|signal me|gift ?cards?|bitcoin|btc|usdt|ethereum|monero|crypto(?:currency)?|western union|moneygram|wire transfer|by wire|tarjetas? (?:de )?regalo|geschenkkarten?|cartes? cadeaux?|carte regalo)\b"#
    )

    private static let secret = #"(?:passwords?|passcode|pin|cvv|card (?:number|details)|(?:sign|log)[- ]?in details|credentials|social security(?: number)?|ssn|iban|(?:bank|account) (?:details|number)|sort code|routing number|direct deposit details|(?:copy|photo|picture|scan) of (?:your|the) (?:id|passport|licen[sc]e|card)|current code|date of birth|passwort|kontodaten|contraseña|datos bancarios|mot de passe|coordonnées bancaires|ausweis\w*|ihrem passwort|bankverbindung|bankdaten|personalausweis\w*|verification code|su clave|(?:recovery|seed) phrase|frase de recuperación|frase semilla)"#
    /// Something no honest mail asks for in a reply or behind its link.
    private static let wantsSecret = OutsideText.wording(
        #"(?<!never )(?<!not )(?<!n't )\b(?:confirm|verify|validate|enter|re-?enter|send|reply|replying|provide|submit|share|give|tell|need|update|forward|complete|including|with|bestätigen|senden|melden|confirme|verifique|envíe|confirmez|envoyez|connectez|inicie|accedi)\b"# + gap(60) + #"\b"# + secret + #"\b"#
            + #"|\b(?:sign|log)[- ]?in (?:\w+ ){0,2}with your (?:\w+[- ]){0,2}(?:credentials|password|account|e-?mail|extension|details|id)\b"#
    )
    static func asksForSecret(_ text: String) -> Bool { hits(wantsSecret, text) }

    /// Writing from somewhere new, with a reason why.
    private static let offChannel = OutsideText.wording(
        #"\b(?:work|usual|other|old|office|main|regular) (?:e-?mail|phone|account|laptop|address) (?:is|was|isn't|got|has been) (?:locked|down|not working|broken|hacked|blocked|full)\b|\bwriting (?:to you )?from (?:this|my personal|another|a different|a friend's)\b|\b(?:temporary|new|personal) (?:e-?mail|address|number|phone)\b|\blocked out of\b"#
    )

    private static let phone = #"\+?\(?\d(?:[ .()-]{0,2}\d){7,13}\b"#
    private static let money = #"(?:[$€£¥]\s?\d|\d+(?:[.,]\d+)* ?(?:dollars|euros?|pounds|usd|eur|gbp|chf|bucks|€)|\b\d{2,5} (?:for|to) (?:a|my|the)\b|\b(?:money|cash|funds|geld|dinero|argent|soldi)\b)"#

    // Broad on purpose: the signs decide.
    private static let stories: [Story] = [
        Story("a fee to release a parcel or settle a toll", needs: 1, lure: [
            #"\b(?:parcels?|packages?|shipments?|deliver(?:y|ies)|courier|customs|tolls?|toll ?road|e-?z[- ]?pass|sunpass|fastrak|txtag|express ?lanes?|parking (?:violation|ticket|charge))\b"#,
            #"\b(?:paket|sendung|zoll|maut|colis|livraison|douane|péage|paquete|envío|aduana|peaje|zollgebühr|pacco|spedizione|dogana)\b"#,
        ], ask: [
            #"\b(?:pay|settle|clear|cover|submit)\b"# + gap(50) + #"\b(?:fees?|charges?|balance|tolls?|duty|duties|postage|amount|violation|surcharge)\b"#,
            #"\b(?:unpaid|outstanding|overdue|past[- ]due|underpaid|missing|insufficient)\b"# + gap(30) + #"\b(?:tolls?|fees?|balance|charges?|postage|duty|address|payment|invoice)\b"#,
            #"\b(?:fee|charge|duty|payment|surcharge)\b"# + gap(40) + #"\b(?:is due|required|to release|needed|outstanding|before)\b"#,
            #"\b(?:update|confirm|correct|complete|verify)\b"# + gap(30) + #"\b(?:delivery|shipping|your|the)\b"# + gap(20) + #"\b(?:address|details|information|form|declaration)\b"#,
            #"\b(?:re-?schedul\w*|redeliver\w*|new (?:window|time|date|slot)|try again|schedule (?:a |the |your )?deliver\w*|(?:outstanding|open|small) (?:payment|amount))\b"#,
            #"\b(?:gebühr|(?:be)?zahl\w*|begleich\w*|frais|payer|régler|réglez|tasa|pagar|pague|pago|regularic\w*|abon\w+|importe|costi|pagare)\b"#,
        ]),
        Story("a charge you did not make, with a number to call", needs: 1, lure: [
            #"\b(?:renew(?:ed|al|s)?|subscription|auto-?(?:renew|debit|pay)\w*|charged|debited|order|invoice|purchase|transaction|membership|protection plan|antivirus|bills?|your plan|factura|rechnung|facture|fattura|cargo|abo(?:nnement)?|withdrawal|transfer request)\b"#,
        ], ask: [
            #"\b(?:call|dial|phone|ring|team|support|helpline|desk|llam\w*|contact|rufen|appelez|chiam\w*)\b[^\n]{0,90}"# + phone,
            #"\b(?:call|dial|phone|ring|speak (?:to|with)|contact|reach)\b"# + gap(80) + #"\b(?:cancel|dispute|refund|stop|reverse|decline|unauthori[sz]ed|not recogni[sz]e)\b"# + gap(80) + #"\d{3}"#,
            #"\b(?:cancel|dispute|refund|reverse|stop|not (?:you|placed|authori[sz]ed|made)|(?:didn't|did not|don't|do not) (?:make|authori[sz]e|place|request|recogni[sz]e))\b(?:[^\n]){0,120}\b(?:call|dial|phone|contact|reach|helpline|toll[- ]free)\b[^\n]{0,60}\d{3}[ .)-]*\d{3}"#,
        ]),
        Story("a charge or bill with a link to check it", needs: 2, lure: [
            #"\b(?:renew(?:ed|al|s)?|subscription|charged|debited|invoice|bill|your plan|membership|payment (?:of|received|failed))\b"#,
        ], ask: [
            #"\b(?:review|view|manage|check|see|update|cancel|dispute|open)\b"# + gap(50) + #"\b(?:billing|charge|payment|statement|subscription|invoice|bill|plan|it|https?)\b"#,
        ]),
        Story("a prize, grant or inheritance to claim", needs: 1, lure: [
            #"\b(?:lottery|jackpot|inheritance|next of kin|unclaimed|dormant account|compensation (?:fund|payment)|(?:cash )?prize|sweepstakes?|late (?:client|husband|father)|deceased|donat(?:e|ion) (?:of|to you)|you(?:'ve| have) (?:been )?(?:won|selected|chosen)|congratulations|lucky winner|loyalty reward|(?:\w+ )?grants?|recover(?:ed|y)? (?:the |your |lost )*(?:funds|crypto|money|losses)|you (?:qualify|are eligible) for|gewonnen|gewinn|erbschaft|lotería|herencia|premio|héritage|loterie|eredità)\b"#,
        ], ask: [
            #"\b(?:claim|reply|respond|contact|send|provide|confirm)\b"# + gap(70) + #"\b(?:prize|reward|details|name|fund|funds|account|address|fee|winnings|bank|gift|card|agent|lawyer|barrister|attorney|me|us)\b"#,
            #"\b(?:processing|transfer|release|handling|legal|shipping|clearance) fee\b|\bpercent (?:of|for)\b|\b\d+ ?% (?:of|for) "#,
            #"\b(?:beanspruch\w*|antwort\w*|reclam\w*|respond\w*|env[ií]\w*|réclam\w*|répond\w*)\b"#,
        ]),
        Story("a threat to publish something private", needs: 1, lure: [
            #"\b(?:web ?cam|your camera|recorded you|(?:copied|stole|took|downloaded|encrypted|exfiltrated)\b"# + gap(40) + #"\b(?:files?|data|computer|server|network|documents)|video of you|recording of you|(?:photos?|pictures?|images?|footage|videos?) (?:\w+ ){0,3}of you|(?:home|phone|laptop) camera|(?:hacked|infected|accessed|compromised|installed|gained access)\b"# + gap(40) + #"\b(?:device|computer|phone|system|accounts?|mailbox)|malware|trojan|spyware|(?:know|have)\b"# + gap(30) + #"\byour passwords?|one of your passwords|browsing (?:history|habits)|adult (?:sites?|websites?)|intimate|explicit|your (?:secret|password is)|dein gerät|votre appareil|tu dispositivo|(?:fotos|vídeos?|imágenes) (?:suy[ao]s|tuy[ao]s)|accedido a (?:su|tu) (?:cámara|dispositivo|ordenador)|(?:photos|vidéos?) de vous)\b"#,
        ], ask: [
            #"\b(?:pay|send|transfer|deposit|bitcoin|btc|monero|wallet|bezahl\w*|payer|payez|pagar|pague)\b"#,
        ]),
        Story("a boss or colleague with a quiet favour", needs: 1, lure: [
            #"\bare you (?:available|free|around|at (?:your|the) (?:desk|office)|in the office|there|busy)\b|\b(?:quick|small|urgent|discreet) (?:task|favou?r|request|errand|thing)\b"#,
            #"\b(?:i'm|i am|i'll be|i will be|stuck|currently) (?:\w+ )?(?:in|on) (?:a |an |back[- ]to[- ]back )?(?:meetings?|conference|call|board)\b|\bcan(?:'t|not) (?:talk|take (?:a )?calls?|call|speak)\b"#,
            #"\bneed (?:you to|your help|a favou?r|something)\b|\bfavor urgente\b|\ben una reunión\b|\bno puedo hablar\b|\bin einer (?:besprechung|sitzung)\b|\ben réunion\b|\bin riunione\b"#,
        ], ask: [
            #"\b(?:reply|respond|e-?mail|text|send|share|forward)\b"# + gap(40) + #"\b(?:me|here|back|your (?:cell|mobile|number|personal)|number|files?|list|records)\b|\bjust reply\b|\breply only\b"#,
            #"\b(?:gift ?cards?|wire|transfer|payment|vendor|invoice|tarjetas? (?:de )?regalo|geschenkkarten?|cartes? cadeaux?|carte regalo|transferencia|überweis\w*|virement|bonifico)\b"#,
        ]),
        Story("a change to where pay or invoices go", needs: 1, lure: [
            #"\b(?:direct deposit|payroll|paychecks?|pay ?slip|salary|wages|gehalt\w*|nómina|salaire|stipendio)\b"#,
        ], ask: [
            #"\b(?:change|update|switch|move|replace|redirect|use|new|different|ändern|aktualisier\w*|cambi\w+|actualic\w*|actualiz\w*|changer|cambiare)\b"# + gap(50) + #"\b(?:accounts?|bank\w*|details|direct deposit|routing|konto|cuenta|compte|conto)\b"#,
            #"\b(?:confirm|verify|validate|review|sign)\b"# + gap(50) + #"\b(?:details|bank\w*|account|adjustment|increase|bonus|statement|portal)\b"#,
        ]),
        Story("a job that pays too easily", needs: 1, lure: [
            #"\b(?:job (?:offer|opening|opportunity)|we(?:'re| are) hiring|part[- ]time|remote (?:job|position|work|role|assistant)|work(?:ing)? from home|recruit(?:er|ing|ment)|shortlisted|mystery shopper|your (?:resume|cv|profile)|vacancy|flexible hours|your application|accepted the offer|onboarding|home-?office|stelle|bewerbung|nebenjob|trabajo desde casa|emploi)\b"#,
        ], ask: [
            #"\b(?:no (?:prior )?(?:experience|interview|skills)|(?:only|just) (?:\w+ )?(?:\d+|one|two) (?:hours?|minutes)|training fee|registration fee|deposit (?:the|this|a) che(?:ck|que)|start-?up (?:kit|fee)|buy (?:the |your )?equipment)\b"#,
            #"\b(?:senden|schicken|envíe|envoyez)\b"# + gap(50) + #"\b(?:bankdaten|personalausweis\w*|datos bancarios|dni|coordonnées bancaires|pièce d'identité)\b"#,
            #"\b(?:whats ?app|telegram|text (?:me|us|our|this))\b|\b(?:send|provide|reply with|submit|complete|including|with)\b"# + gap(50) + #"\b(?:bank|social security|ssn|id card|driver|passport|date of birth|iban|direct deposit|(?:copy|scan) of your passport|(?:copy|photo) of your id|id)\b|\b(?:day|week|month|hour)\b"# + gap(40) + #"\b(?:send|reply|register|registration|apply)\b"#,
        ]),
        Story("a booking paid outside the booking site", needs: 1, lure: [
            #"\b(?:reservation|booking|your stay|check-?in date|host|accommodation|hotel)\b"#,
        ], ask: [
            #"\b(?:pay|send|transfer)\b"# + gap(50) + #"\b(?:directly|host|owner|by (?:bank )?transfer|wire|whats ?app)\b|\b(?:re-?confirm|verify|validate)\b"# + gap(40) + #"\bcards?\b"#,
        ]),
        Story("a charity that wants it by transfer, now", needs: 1, lure: [
            #"\b(?:donat\w+|charity|appeal|relief|spende\w*|donación|don(?:s|ation)|fundraiser)\b"#,
        ], ask: [
            #"\b(?:immediate|direct|bank|wire) transfer\b|\btransfer\b"# + gap(40) + #"\baccount below\b|\b(?:gift ?cards?|bitcoin|crypto\w*|western union)\b|\bcopy of your transfer\b"#,
        ]),
        Story("a request for a sign-in code", needs: 0, lure: [
            #"\b(?:codes?|pin|código|codice)\b(?:[^\n]){0,120}\b(?:sms|texts?|texted|phone|bank|digits?|sign-?in|log-?in|verification|one-time|erhalten|received|recib\w*|reçu|ricevuto|arriv\w*)\b|\b(?:sms|texted|digit|verification|one-time|bank|sign-?in|log-?in|security)\b(?:[^\n]){0,60}\bcodes?\b"#,
        ], ask: [
            #"(?<!never )(?<!not )(?<!n't )(?<!will )(?<!'ll )(?<!to )\b(?:send|forward|text|give|tell|read|share|pass|e-?mail) (?:it|that|this|the (?:code|number)|them) (?:\w+ )?(?:to me|to us|me|back|here|over|on)\b"#,
            #"(?<!never )(?<!not )(?<!n't )(?<!will )(?<!'ll )\b(?:send|forward|text|give|tell|read|share|senden sie|schicken sie|schick|env[ií]\w*|mánd\w*|envoyez|invia\w*) (?:me|us|uns|mir|nos|nous|back)?\s*(?:the|that|your|den|el|le|il)?\s*(?:\w+[- ]){0,3}(?<!zip )(?<!promo )(?<!post )(?<!area )(?<!gate )(?<!door )(?<!discount )(?<!dress )(?<!source )(?:codes?|código|codice)\b"#,
            #"\bneed (?:the|your|that)\b"# + gap(20) + #"\bcode\b|\breply with (?:it|the code)\b"#,
            #"\b(?:by )?(?:reply|replying|respond|responding|answering)\b"# + gap(40) + #"\b(?:codes?|pin)\b"#,
        ]),
        Story("gift cards bought for somebody else", needs: 2, lure: [
            #"\b(?:gift|itunes|steam|apple|google play|amazon|store|prepaid) ?(?:cards?|vouchers?)\b"#,
        ], ask: [
            #"\b(?:buy|purchase|get|pick up|grab|send|need|order)\b"# + gap(60) + #"\b(?:cards|vouchers|codes)\b|\breimburse\b|\bpay you back\b"#,
        ]),
        Story("a request to send money", needs: 2, lure: [
            #"\b(?:please|kindly|must|need(?:s|ed)? (?:you )?to|have to|can you|could you|would you)\b"# + gap(60) + #"\b(?:wire|transfer|send|pay|settle|process)\b"#,
        ], ask: [
            #"\b(?:wire|transfer|send|pay|settle|process)\b"# + gap(50) + money,
        ]),
        Story("gift card codes sent back", needs: 0, lure: [
            #"\b(?:gift|itunes|steam|apple|google play|amazon|prepaid) ?cards?\b"#,
        ], ask: [
            #"\b(?:send|text|e-?mail|share|read|scratch|photo\w*|picture)\b"# + gap(50) + #"\b(?:codes?|numbers? on|back of|receipts?)\b"#,
        ]),
        Story("an investment that cannot lose", needs: 1, lure: [
            #"\b(?:bitcoin|btc|crypto\w*|ethereum|usdt|forex|trading|invest(?:ment|or|ing)?|staking|tokens?|airdrop|portfolio|wallet|billetera|monedero|anlage|inversión|investissement)\b"#,
        ], ask: [
            #"\b(?:guaranteed?|risk[- ]free|double (?:your|the)|triple your|garantiert\w*|garantiz\w*|garanti\w*)\b|\b(?:daily|weekly|monthly) (?:returns?|profits?|earnings|payouts?)\b|\d+ ?% (?:\w+ )?(?:returns?|profits?|daily|weekly|monthly|a day|a week|per)\b"#,
            #"\b(?:connect|link|validate|verify|synchroni[sz]e|restore|import) (?:\w+ ){0,2}wallet\b|\b(?:seed|recovery|secret) (?:phrase|words)\b|\bfrase (?:de recuperación|semilla|secreta)\b|\bminimum (?:deposit|investment)\b|\bwithdraw(?:al)? (?:is |are )?(?:pending|ready|fee)\b"#,
        ]),
        Story("returns nobody can promise", needs: 0, lure: [
            #"\b(?:bitcoin|btc|crypto\w*|ethereum|usdt|forex|trading|invest(?:ment|or|ing)?|fund|savings|deposit|platform)\b"#,
        ], ask: [
            #"\b(?:[3-9]|\d{2,})(?:[.,]\d+)? ?(?:%|percent|per cent) (?:a|per|each|every) (?:day|week|month)\b|\bguaranteed\b"# + gap(25) + #"\b(?:returns?|profits?|income|yield)\b|\b(?:double|triple) your (?:money|investment|deposit|bitcoin|crypto\w*|savings)\b"#,
        ]),
        Story("affection first, then a bill", needs: 0, lure: [
            #"\bmy (?:love|dear(?:est)?|darling|sweetheart|heart|queen|king)\b|\bmein(?:e)? (?:lieb\w+|schatz|herz)\b|\bmi (?:amor|vida|cielo|corazón)\b|\bmon (?:amour|cœur|chéri|ange)\b|\bmio amore\b|\b(?:finally|until we|our first|can't wait to|cannot wait to) meet(?:ing)?\b|\bcounting the days\b"#,
        ], ask: [
            #"\b(?:cover|pay|send|lend|transfer|buy)\b"# + gap(40) + #"\b(?:for me|me)\b|\b(?:pay|zahle|zahl) (?:you|dir|it|te|everything|alles)\b"# + gap(20) + #"\b(?:back|zurück)\b|\b(?:kannst du|puedes|peux-tu|puoi)\b"# + gap(40) + #"\b(?:übernehm\w*|überweis\w*|schick\w*|enviar\w*|pagar\w*|envoyer|payer|mandar\w*)\b"#,
        ]),
        Story("someone close who suddenly needs money", needs: 1, lure: [
            #"\b(?:lost|broke|broken|dropped|stolen|stole|cracked|smashed)\b"# + gap(20) + #"\b(?:phone|wallet|passport|bags?|purse|cards?)\b|\bstranded\b|\b(?:new|temporary|friend's|different) (?:phone |cell )?(?:number|phone)\b|\b(?:in|from) (?:jail|custody|(?:the )?(?:hospital|police station))\b|\bbail\b|\bstuck (?:at|in|here)\b|\b(?:had a|have a|in) (?:\w+ )?(?:problem|trouble)\b|\bcan(?:'t|not) access my (?:bank|money|account|cards?)\b|\bcards? (?:will not|won't|doesn't|does not|isn't|is not|was not|stopped) (?:work\w*|go through|accepted)\b|\b(?:wallet|phone|purse|bag) (?:was|got|has been|is) (?:stolen|lost|broken|gone)\b|\b(?:mugged|robbed|emergency|(?:car|serious|bad|an) accident|(?:at|in) (?:the )?hospital|(?:base|unit) commander|my (?:leave|deployment)|being held|the bond|bond to be)\b"#,
            #"\bmy (?:love|dear(?:est)?|darling|sweetheart|heart|queen|king)\b|\b(?:widow(?:er)?|deployed|oil rig|on a ship|peacekeep\w*|since we (?:met|started talking|matched))\b"#,
            #"\b(?:neues handy|handy (?:verloren|kaputt)|neue nummer|perd[íi] (?:todo|mi|el|la)|en el extranjero|en problemas|alles verloren|im ausland|à l'étranger|j'ai perdu|(?:rompió|roto|perdido|robaron) (?:el |mi )?(?:móvil|teléfono|celular)|móvil (?:roto|perdido)|nuevo número|número nuevo|cambié de número|atrapad\w+|kein bargeld|sin efectivo|perdu mon (?:téléphone|portefeuille)|nouveau numéro|telefono rotto|nuovo numero)\b"#,
        ], ask: [
            #"\b(?:send|transfer|wire|lend|loan|borrow|pay|cover|help|needs?|wants?|necesit\w*|brauche|besoin|bisogno|überweis\w*|schick\w*|env[ií]\w*|mand\w*|prest\w*|envoy\w*|prêt\w*|virement)\b"# + gap(60) + money,
            money + gap(40) + #"\b(?:to|for|by|on) (?:me|my|this|the|zelle|venmo|bail|flight|ticket|hospital|visa)\b"#,
        ]),
        Story("a home to rent that nobody can see", needs: 1, lure: [
            #"\b(?:apartment|flat|rental|rent|lease|studio|condo|property|room|landlord|wohnung|miete|piso|alquiler|appartement|loyer)\b"#,
        ], ask: [
            #"\bby (?:zelle|wire|bank transfer|venmo|cash ?app)\b"#,
            #"\b(?:abroad|overseas|out of (?:the )?(?:country|state|town)|cannot (?:show|meet)|can't (?:show|meet)|unable to (?:show|meet)|sight unseen|without (?:a )?viewing|(?:mail|ship|send|courier|post) (?:you )?(?:the )?keys|im ausland|en el extranjero|à l'étranger)\b"#,
            #"\bfuera del país\b|\b(?:enviaré|mandaré|envío|mando) las llaves\b|\bfianza\b"# + gap(40) + #"\btransferencia\b"#,
            #"\b(?:wire|transfer|send|pay|zelle)\b"# + gap(50) + #"\bdeposit\b|\bdeposit\b"# + gap(50) + #"\b(?:wire|transfer|zelle|account below|hold|secure (?:it|the))\b"#,
        ]),
        Story("a code to scan to keep or open something", needs: 1, lure: [
            #"\bqr[- ]?codes?\b|\bscan (?:the|this|below|with your (?:phone|camera))\b|\bcódigo qr\b|\bcode qr\b"#,
        ], ask: [
            #"\b(?:sign[- ]?in|log[- ]?in|passwords?|authenticat\w*|mfa|2fa|two[- ]factor|verif\w*|re-?activat\w*|payroll|benefits|secure(?:d)? (?:message|document|file)|keep (?:your )?access|unpaid|fine|bonus|expires?|re-?enrol\w*|identity)\b"#,
        ]),
        Story("a document or voicemail that wants a sign-in", needs: 2, lure: [
            #"\bvoice ?(?:mail|message|note)s?\b|\bmissed call\b|\b(?:e-?)?fax\b|\bshared (?:a |an |the )?(?:\w+ )?(?:documents?|files?|folder|link)\b|\b(?:documents?|files?|contract|agreement|proposal|statement|invoice|report)\b"# + gap(30) + #"\b(?:ready|waiting|shared|pending|awaiting|attached|for your (?:review|signature))\b|\b(?:encrypted|secured?|protected|confidential) (?:message|document|file|mail|pdf)\b|\bscanned (?:document|copy|file)\b|\be-?sign(?:ature)?\b|\b(?:partagé|compartido|geteilt|freigegeben|condiviso)\b"# + gap(40) + #"\b(?:documents?|documento|dokument|fichier|archivo|datei)\b|\b(?:documents?|documento|dokument|fichier|archivo|datei)\b"# + gap(40) + #"\b(?:partagé|compartido|geteilt|freigegeben|condiviso)\b|\bshared drive\b|\bheld (?:messages?|mail)\b|\bquarantin\w*"#,
        ], ask: [
            #"\blisten\b\s*:|\b(?:connectez-vous|consulter|ouvrir|anmelden|öffnen|ansehen|inicie sesión|abrir|accedi)\b"#,
            #"\b(?:sign|log)[- ]?in\b|\b(?:your|the|with|enter|e-?mail) (?:\w+ )?(?:password|credentials|e-?mail (?:address|account))\b|\b(?:listen|view|open|review|release|access|download|preview|retrieve|see|look(?:ing)? at)\b"# + gap(40) + #"\b(?:message|voicemail|document|file|here|below|portal|link|messages|attachment|recording|it|contract|invoice)\b|\b(?:take|taking|have) a (?:quick )?look\b|\blink is\b"#,
        ]),
        Story("trouble with an account that you must fix now", needs: 2, lure: [
            #"\b(?:accounts?|mailbox|inbox|cards?|profile|access|membership|subscription|wallet|storage|apple id|e-?mail|sign-?in|password|payment(?: method)?|billing)\b"# + gap(50) + #"\b(?:suspend\w*|lock\w*|disabl\w*|deactivat\w*|terminat\w*|limited|restrict\w*|clos(?:ed|ure)|delet\w*|expir\w*|over (?:its )?quota|full|on hold|paused|blocked|fail(?:ed|ure)|declin\w*|compromised|unverified|not (?:be )?(?:processed|verified))\b"#,
            #"\b(?:noticed|detected|blocked|saw|spotted) (?:a |an |some )?(?:\w+ )?(?:sign-?in|log-?in|attempt|access)\b|\bfrom (?:a |an )(?:new|different|unknown|unfamiliar) (?:city|device|location|country|place|browser)\b|\b(?:postfach|speicher|mailbox|buzón|boîte)\b"# + gap(50) + #"\b(?:voll|lleno|pleine|warteschlange|prozent|percent|exceeded|limite?|límite)\b"#,
            #"\b(?:unusual|suspicious|unrecogni[sz]ed|unauthori[sz]ed|new|strange|irregular) (?:sign-?in|activity|log-?in|transaction|device|access|charge)\b|\breported (?:lost|stolen)\b|\btax (?:number|id|account|record|file)\b|\b(?:mailbox|storage) (?:is )?(?:almost |nearly )?full\b|\bover quota\b"#,
            #"\b(?:konto|zugang|karte|postfach|cuenta|tarjeta|acceso|buzón|compte|carte|accès|boîte|account|accesso|carta|passwort|mot de passe|contraseña)\b"# + gap(50) + #"\b(?:gesperrt|eingeschränkt|gelöscht|abgelaufen|suspendid\w*|bloquead\w*|limitad\w*|vencid\w*|suspendu\w*|bloqué\w*|limité\w*|expir\w*|sospes\w*|bloccat\w*|läuft (?:\w+ ){0,2}ab|expire|caduca|vence|scade)\b"#,
        ], ask: [
            #"\b(?:confirm|verify|validate|re-?activate|unlock|restore|update|upgrade|renew|release|recover|secure|review|keep|re-?enter|submit|provide|log in|sign in|enter)\b"# + gap(50) + #"\b(?:identity|accounts?|access|password|details|mailbox|now|here|below|link|digits|information|payment|card|activity|billing|credentials|https?|it|storage|messages|same)\b"#,
            #"\b(?:connectez-vous|cliquez|inicie sesión|melden sie sich|bestätig\w*|verifizier\w*|aktualisier\w*|entsperr\w*|confirm\w*|verifi\w*|vérifi\w*|actualic\w*|actualiz\w*|mett\w* à jour|rétabl\w*|sblocc\w*|aggiorn\w*)\b"#,
        ]),
        Story("a refund that needs your details first", needs: 1, lure: [
            #"\b(?:refunds?|rebate|reimbursement|overpa(?:id|yment)|stimulus|tax (?:credit|return)|council tax|\w*erstattung|remboursement|reembolso|devolución|rimborso|a su nombre|agencia tributaria|hacienda|finanzamt|impôts)\b"#,
        ], ask: [
            #"\b(?:claim|collect|submit|confirm|provide|enter|verify|complete|accept|receive)\b"# + gap(60) + #"\b(?:refund|form|bank|card|identity|details|account|deposit|here|link|https?|it at)\b"#,
            #"\b(?:waiting|pending)\b"# + gap(30) + #"\b(?:bank|card|your) (?:details|account|confirmation)\b|\b(?:bestätig\w*|einreich\w*|formular|compl[eé]t\w*|formulaire|confirm\w*|verifi\w*|formulario|reclam\w*|cobr\w*|récupér\w*|abhol\w*|rellen\w*|modulo|compil\w*)\b"#,
        ]),
        Story("an arrest or lawsuit you can pay to avoid", needs: 1, lure: [
            #"\b(?:arrest|warrant|lawsuit|legal (?:action|proceedings|matter)|detained|bail|law enforcement|immigration|social security number|jury duty|federal|back taxes|tax debt|prosecut\w*)\b"#,
        ], ask: [
            #"\b(?:pay|settle|call|contact|reply|resolve|fine)\b"# + gap(60) + #"\b(?:now|immediately|today|fine|fee|amount|balance|officer|agent|department|case|avoid|within|[$€£]\s?\d)"#,
        ]),
    ]

    private static func hits(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Enough of any letter that wants something, and little enough that a huge one costs no more.
    private static let readLimit = 24000

    /// The sentences of `text`, their ends included. In one pass: a pattern would
    /// take a hostile text without a full stop far too long.
    private static func sentences(_ text: String) -> [String] {
        var found: [String] = []
        var current = ""
        var ended = false
        for character in text {
            if ended, character.isWhitespace || character == "\n" {
                found.append(current)
                current = ""
            }
            ended = ".!?".contains(character) || character == "\n" || current.count > 2000
            current.append(character)
        }
        return found + [current]
    }

    /// One paragraph a line, so a sentence broken over lines reads as one.
    static func flowing(_ text: String) -> String {
        OutsideText.plain(String(text.prefix(readLimit))).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: "\n\n").map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.joined(separator: "\n")
    }

    private static let disclaimer = OutsideText.wording(
        #"(?<!if you )(?<!if we )(?<!unless you )\b(?:never|will not|won't|do not|don't|nunca|niemals|nie|jamais|mai)\b[^.!?\n]{0,60}\b(?:ask|asks|asking|request|requests|share|send|reply|respond|forward|give|disclose|pedi\w*|solicit\w*|compart\w*|fragen|bitten|weiter\w*|teilen|demand\w*|partag\w*|chied\w*)\b"#
    )

    /// `text` without the sentences that say what nobody will ask or should do.
    static func withoutDisclaimers(_ text: String) -> String {
        sentences(text).filter { !hits(disclaimer, $0) }.joined(separator: " ")
    }

    /// The first story `text` tells with signs enough, in Pippin's words.
    /// `caution` asks for more signs where the sender has a good name to lose.
    static func told(in text: String, signs: Signs, caution: Int = 0) -> String? {
        let claims = withoutDisclaimers(text)
        let candidates = stories.filter { hits($0.lure, claims) && hits($0.ask, claims) }
        guard !candidates.isEmpty else { return nil }
        let spoken = [pressure, nameless, offTheRecord, offChannel].count(where: { hits($0, text) }) + (hits(wantsSecret, claims) ? 1 : 0)
        return candidates.first { spoken + signs.weight >= $0.needs + caution }?.what
    }
}
