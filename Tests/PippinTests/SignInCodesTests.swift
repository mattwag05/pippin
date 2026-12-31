@testable import PippinLib
import XCTest

/// Which texts lose their code for an agent, and which stay whole. Every
/// message here is made up.
final class SignInCodesTests: XCTestCase {
    private func hidden(_ text: String) -> String { SignInCodes.hide(in: text) }

    func testSignInCodesAreHidden() {
        let codes: [(text: String, code: String)] = [
            ("Your Acme verification code is 482913.", "482913"),
            ("482913 is your Acme verification code", "482913"),
            ("G-482913 is your Google verification code.", "482913"),
            ("Acme: 4829 is your one-time passcode. It expires in 10 minutes.", "4829"),
            ("Your Rides code is 4829. Never share this code.", "4829"),
            ("<#> Your Chat code: 482-913\nDon’t share this code with others", "482-913"),
            ("Use 482 913 to log in to Acme.", "482 913"),
            ("Your login code: 4 8 2 9 1 3", "4 8 2 9 1 3"),
            ("Your account code is F7K2P. Do not share it.", "F7K2P"),
            ("Your code is 48291375", "48291375"),
            ("Your Acme code is: 48291", "48291"),
            ("code:482913 security code", "482913"),
            ("Enter KXTRNB to continue. Your sign-in code is KXTRNB", "KXTRNB"),
            ("Your temporary password is xK9-ab2f. Change it after you sign in.", "xK9-ab2f"),
            ("482913 is your code. @acme.example #482913", "482913"),
            ("Tu código de verificación es 482913", "482913"),
            ("Votre code de sécurité est 482913", "482913"),
            ("Ihr Bestätigungscode lautet 482913", "482913"),
            ("Ihr Code lautet 482913. Er ist 10 Minuten gültig.", "482913"),
            ("Il tuo codice è 482913", "482913"),
            ("Ваш код: 482913", "482913"),
            ("【Acme】您的验证码是482913,5分钟内有效", "482913"),
            ("認証コード:482913", "482913"),
            (" 482913 ", "482913"),
            ("Mom here, the bank just sent me a security code, it's 482913", "482913"),
        ]
        for (text, code) in codes {
            let result = hidden(text)
            XCTAssertFalse(result.contains(code), "still shows the code: \(result)")
            XCTAssertTrue(result.contains(SignInCodes.mark), result)
        }
    }

    func testOrdinaryTextsStayWhole() {
        for text in [
            "Dinner at 7:30, table for 4",
            "The gate code is 4829",
            "Your pickup code is 48291",
            "Use promo code SAVE20 for 20% off",
            "Your 10 EUR discount code SPRING25 expires tonight at midnight.",
            "Zip code 11222, right?",
            "Error code 50032 again",
            "It costs $1250.00, or 1,250 if you pay cash",
            "Call me at 555-0142 or +15551234567",
            "Flight 1482 lands at 18:45 on 12/31/2026",
            "See you in 2027!",
            "I pushed the code, 4000 lines of it",
            "",
        ] {
            XCTAssertEqual(hidden(text), text)
        }
    }

    func testTheRestOfTheMessageStays() {
        XCTAssertEqual(
            hidden("Acme: 482913 is your verification code. It was asked for at 18:45."),
            "Acme: [code hidden] is your verification code. It was asked for at 18:45."
        )
    }

    /// Messages marks a code it recognized in the stored message, whatever the wording.
    func testACodeMessagesItselfMarkedIsHidden() {
        let marked = Data("streamtyped __kIMOneTimeCodeAttributeName".utf8)
        XCTAssertEqual(SignInCodes.hide(in: "Acme 4829", attributedBody: marked), "Acme [code hidden]")
        XCTAssertEqual(SignInCodes.hide(in: "Acme 4829", attributedBody: Data("streamtyped".utf8)), "Acme 4829")
    }

    /// The longest texts a phone sends take no noticeable time.
    func testALongTextIsQuick() {
        let start = Date()
        for text in [
            String(repeating: "your code ", count: 5000), String(repeating: "1 ", count: 20000),
            String(repeating: "A1", count: 20000), "code " + String(repeating: "x ", count: 20000),
        ] { _ = hidden(text) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testOnlyAgentsLoseCodesAndTheOwnerCanTurnItOff() throws {
        let agent = CallerIdentity.local.childEnvironment
        XCTAssertFalse(SignInCodes.hidden(config: nil, environment: [:]))
        XCTAssertTrue(SignInCodes.hidden(config: nil, environment: agent))
        XCTAssertTrue(SignInCodes.hidden(config: nil, environment: CallerIdentity.agent("agent-a").childEnvironment))
        let off = try JSONDecoder().decode(PippinConfig.self, from: Data(#"{"messages":{"showCodesToAgents":true}}"#.utf8))
        XCTAssertFalse(SignInCodes.hidden(config: off, environment: agent))
    }
}
