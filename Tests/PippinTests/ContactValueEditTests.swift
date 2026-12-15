import Contacts
@testable import PippinLib
import XCTest

final class ContactValueEditTests: XCTestCase {
    private func phone(_ label: String?, _ number: String) -> CNLabeledValue<CNPhoneNumber> {
        CNLabeledValue(label: label, value: CNPhoneNumber(stringValue: number))
    }

    private lazy var three = [
        phone(CNLabelHome, "+1 (555) 123-0001"), phone(CNLabelWork, "555-123-0002"), phone("Boat", "555-123-0003"),
    ]

    private func shape(_ values: [CNLabeledValue<CNPhoneNumber>]) -> [[String?]] {
        values.map { [$0.label, $0.value.stringValue] }
    }

    func testAddKeepsEveryExistingPhoneAndItsLabel() throws {
        let edited = try ContactValueEdit(add: ["iphone:555-123-0004", "555-123-0005"]).applyToPhones(three)
        XCTAssertEqual(Array(edited.values.prefix(3)), three)
        XCTAssertEqual(shape(Array(edited.values.dropFirst(3))), [
            [CNLabelPhoneNumberiPhone, "555-123-0004"], [CNLabelPhoneNumberMobile, "555-123-0005"],
        ])
        XCTAssertEqual(edited.warnings, [])
    }

    func testAddingANumberTheContactHasIsSkippedWithAWarning() throws {
        let edited = try ContactValueEdit(add: ["5551230001"]).applyToPhones(three)
        XCTAssertEqual(edited.values, three)
        XCTAssertEqual(edited.warnings.count, 1)
    }

    func testRemoveTakesOutOnlyTheNamedPhone() throws {
        let edited = try ContactValueEdit(remove: ["5551230001"]).applyToPhones(three)
        XCTAssertEqual(edited.values, Array(three.dropFirst()))
    }

    func testRemovingAnAbsentValueFails() {
        XCTAssertThrowsError(try ContactValueEdit(remove: ["555-999-9999"]).applyToPhones(three)) { error in
            XCTAssertEqual(agentErrorCode(for: error), "contact_value_not_found")
        }
    }

    func testReplaceWarnsWhenItDropsPhones() throws {
        let edited = try ContactValueEdit(replace: ["555-123-0009"]).applyToPhones(three)
        // With no label given the slot keeps the one it had.
        XCTAssertEqual(shape(edited.values), [[CNLabelHome, "555-123-0009"]])
        XCTAssertTrue(edited.warnings.first?.contains("3 of the contact's 3") == true, "\(edited.warnings)")
        XCTAssertEqual(try ContactValueEdit(replace: ["none"]).applyToPhones(three).values, [])
    }

    func testReplaceOfASinglePhoneDoesNotWarn() throws {
        XCTAssertEqual(try ContactValueEdit(replace: ["555-123-0009"]).applyToPhones([three[0]]).warnings, [])
    }

    func testWhatShowPrintsRoundTripsThroughReplace() throws {
        let labels = [CNLabelHome, CNLabelPhoneNumberWorkFax, CNLabelPhoneNumberiPhone, "Boat: spare", nil]
        let before = labels.map { phone($0, "555-123-0001") }
        let entries = before.map { item in
            (item.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? "") + ":" + item.value.stringValue
        }
        XCTAssertEqual(try shape(ContactValueEdit(replace: entries).applyToPhones([]).values), shape(before))
    }

    func testEmailsMatchWithoutCase() throws {
        let emails = [CNLabeledValue(label: CNLabelHome, value: "Ada@Example.com" as NSString)]
        XCTAssertEqual(try ContactValueEdit(remove: ["ada@example.com"]).applyToEmails(emails).values, [])
    }

    func testInvalidCombinationsAreRefused() {
        for arguments in [
            ["--phone", "1", "--add-phone", "2"], ["--email", "none", "--email", "a@example.com"],
            ["--phone", "home:"], ["--remove-phone", "none"],
        ] {
            XCTAssertThrowsError(try ContactsCommand.EditContact.parse(["id-1"] + arguments), "\(arguments)")
        }
        XCTAssertNoThrow(try ContactsCommand.EditContact.parse(["id-1", "--add-phone", "home:1", "--remove-phone", "2"]))
    }
}
