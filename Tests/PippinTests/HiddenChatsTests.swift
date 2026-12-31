import GRDB
@testable import PippinLib
import XCTest

/// Entries that 3.1 saved exactly as they were typed hide the chat they were written for.
final class HiddenChatsTests: XCTestCase {
    private var db: MessagesDatabase!
    private var sandbox: MessagesCommandSandbox!
    private var contacts: [HiddenChats.Person] = []

    /// The people here, by the chat with each: two US numbers, one in the UK, one in France, a
    /// short code, an address, a number whose digits macOS masks, and two groups.
    private static let chats = [
        "any;-;+15550100001", "any;-;+15550100002", "any;-;+442079460958", "any;-;+33612345678", "any;-;262966",
        "any;-;sam@example.com", "any;-;+1555***7777", "any;+;chat900", "any;+;chat901",
    ]

    override func setUpWithError() throws {
        sandbox = try MessagesCommandSandbox()
        let queue = try DatabaseQueue(path: sandbox.dbPath)
        try queue.write { db in
            try db.execute(sql: "DELETE FROM chat; DELETE FROM handle; DELETE FROM chat_handle_join; DELETE FROM chat_message_join; DELETE FROM message;")
            for (index, guid) in Self.chats.enumerated() {
                let handle = try String(XCTUnwrap(guid.split(separator: ";").last))
                let isGroup = handle.hasPrefix("chat")
                try db.execute(
                    sql: "INSERT INTO chat (ROWID, guid, chat_identifier, service_name, display_name, style) VALUES (?, ?, ?, 'iMessage', ?, ?)",
                    arguments: [index + 1, guid, handle, handle == "chat900" ? "Ski Trip" : handle == "chat901" ? "Samba class" : nil, isGroup ? 43 : 45]
                )
                if !isGroup {
                    try db.execute(sql: "INSERT INTO handle (ROWID, id, service) VALUES (?, ?, 'iMessage')", arguments: [index + 1, handle])
                    try db.execute(sql: "INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (?, ?)", arguments: [index + 1, index + 1])
                }
                try db.execute(
                    sql: "INSERT INTO message (ROWID, guid, text, date, handle_id, is_from_me, is_read, service) VALUES (?, ?, ?, 820000000000000000, ?, 0, 1, 'iMessage')",
                    arguments: [index + 1, "m\(index + 1)", "words number \(index + 1)", isGroup ? 1 : index + 1]
                )
                try db.execute(sql: "INSERT INTO chat_message_join (chat_id, message_id) VALUES (?, ?)", arguments: [index + 1, index + 1])
            }
        }
        db = try MessagesDatabase(dbPath: sandbox.dbPath)
        contacts = [
            .init(name: "Sam Rivera", handles: ["(555) 010-0001", "sam@example.com"]), .init(name: "José Álvarez", handles: ["+1 555 010 0002"]),
            .init(name: "Alex Kim", handles: ["+1 555 010 0555"]), .init(name: "Jean Dupont", handles: ["06 12 34 56 78"]),
            // Shares a phone with Sam, whose card is read first.
            .init(name: "Diane Wood", handles: ["555.010.0001", "diane@example.com"]), .init(name: "Allison Park", handles: ["+1 555 010 0002"]),
            .init(name: "Pat Noone", handles: []),
        ]
    }

    override func tearDown() {
        unsetenv(CallerIdentity.environmentKey)
        sandbox.tearDown()
    }

    /// As Contacts does: each word typed starts a word of the name.
    private func find(_ typed: String) -> [HiddenChats.Person]? {
        ChatName.words(typed).isEmpty ? [] : contacts.filter { person in ChatName.words(typed).allSatisfy { word in ChatName.words(person.name).contains { $0.hasPrefix(word) } } }
    }

    private func hidden(_ typed: String) throws -> HiddenChats {
        try db.hidden([typed], contacts: find)
    }

    private func read(_ typed: String, noContacts: Bool = false) throws -> HiddenChats.Entry {
        try XCTUnwrap(db.hidden([typed], contacts: noContacts ? { _ in nil } : find).entries.first)
    }

    private func hides(_ typed: String, _ chats: [String], guess: Bool = false, line: UInt = #line) throws {
        let entry = try read(typed)
        XCTAssertEqual(Set(entry.chats), Set(chats), typed, line: line)
        XCTAssertEqual(entry.isGuess, guess, typed, line: line)
        XCTAssertTrue(entry.isClear, typed, line: line)
    }

    // MARK: - Reading an entry

    func testANumberHidesItsChatHoweverItWasTyped() throws {
        let ways = [
            "any;-;+15550100001", "iMessage;-;+15550100001", "+15550100001", "5550100001", "15550100001", "(555) 010-0001", "555-010-0001",
            "555.010.0001", "555 010 0001", "555 010 0001 (2)", "+1 (555) 010-0001", "1-555-010-0001", " +15550100001 ", "+5550100001", "001 555 010 0001",
            "555\u{2011}010\u{2011}0001", "555\u{2013}010\u{2013}0001", "+1\u{00a0}555\u{00a0}010\u{00a0}0001", "\u{202a}+1 (555) 010-0001\u{202c}",
            "SMS;-;(555) 010-0001", "tel:+1-555-010-0001", "555-010-0001 ext. 12", "555/010/0001", "555\u{00b7}010\u{00b7}0001", "+1 / 555 / 010 / 0001", "(555)010-0001,", "010-0001", "\u{ff15}550100001",
        ]
        for typed in ways { try hides(typed, ["any;-;+15550100001"]) }
    }

    func testNumbersFromOtherCountries() throws {
        for typed in ["+44 20 7946 0958", "+44 (0)20 7946 0958", "+4402079460958", "020 7946 0958", "0044 20 7946 0958", "011 44 20 7946 0958", "44 20 7946 0958"] {
            try hides(typed, ["any;-;+442079460958"])
        }
        for typed in ["06 12 34 56 78", "+33 6 12 34 56 78", "+33 06 12 34 56 78", "0033612345678"] { try hides(typed, ["any;-;+33612345678"]) }
        // Whole numbers that only end alike are two people.
        XCTAssertEqual(try read("+13612345678").chats, [])
        XCTAssertEqual(try read("+445550100001").chats, [])
        try DatabaseQueue(path: sandbox.dbPath).write { try $0.execute(sql: "INSERT INTO chat (guid, chat_identifier, style) VALUES ('any;-;+525512345678', '+525512345678', 45)") }
        for typed in ["+52 1 55 1234 5678", "+52 55 1234 5678", "55 1234 5678"] { try hides(typed, ["any;-;+525512345678"]) }
    }

    func testOtherWaysToNameAChat() throws {
        for typed in ["262966", "262-966"] { try hides(typed, ["any;-;262966"]) }
        for typed in ["sam@example.com", "Sam@Example.com ", "mailto:sam@example.com", "<sam@example.com>", "sam@example.com."] { try hides(typed, ["any;-;sam@example.com"]) }
        for typed in ["any;+;chat900", "chat900", " Chat900", "iMessage;+;chat900"] { try hides(typed, ["any;+;chat900"]) }
        for typed in ["+1555***7777", "+15551237777", "(555) 123-7777"] { try hides(typed, ["any;-;+1555***7777"]) }
        // Two in one entry are both hidden, and the owner is told.
        for typed in ["555-010-0001, 555-010-0002", "5550100001 5550100002", "555-010-0001 and 555-010-0002", "5550100001/5550100002"] {
            try hides(typed, ["any;-;+15550100001", "any;-;+15550100002"], guess: true)
        }
    }

    /// 3.1 asked for a "thread GUID", so ids are what most people have, some with a note beside them.
    func testAnIdAmongOtherWordsHidesItsChat() throws {
        let (one, two) = ("chat831551415676550949", "chat112233445566778899")
        try DatabaseQueue(path: sandbox.dbPath).write { db in
            for id in [one, two] { try db.execute(sql: "INSERT INTO chat (guid, chat_identifier, style) VALUES (?, ?, 43)", arguments: ["any;+;" + id, id]) }
        }
        for typed in [one, "any;+;\(one)", "\(one) (family)", "any;+;\(one) Book club", "iMessage;+;\(one)", "\"any;+;\(one)\"", "family: \(one)"] {
            try hides(typed, ["any;+;" + one])
        }
        for typed in ["\(one) \(two)", "any;+;\(one), any;+;\(two)", "any;+;\(one);any;+;\(two)", "\(one) and \(two)", "\(one)\n\(two)"] {
            try hides(typed, ["any;+;" + one, "any;+;" + two], guess: true)
        }
        for typed in ["any;+;\(one), +15550100001", "\(one), (555) 010-0001", "any;-;+15550100001, any;+;\(one)"] {
            try hides(typed, ["any;+;" + one, "any;-;+15550100001"], guess: true)
        }
        for typed in ["any;+;\(one), Dr. Osei", "any;-;+15550100001, Dr. Osei"] { XCTAssertFalse(try read(typed).isClear, typed) }
        try hides("+15550100002;+15550100001", ["any;-;+15550100001", "any;-;+15550100002"], guess: true)
        try hides("chat999999999999999999 (old)", [])
    }

    func testANumberWithNoConversationYetIsClear() throws {
        for typed in ["(555) 010-7070", "+15550107070", "any;-;+15550107070", "SMS;-;12345678", "any;-;AMAZON", "chat555", "someone@example.com", "", "262967", "26B042730589454e979cd9758cedc855"] {
            let entry = try read(typed)
            XCTAssertEqual(entry.chats, [], typed)
            XCTAssertTrue(entry.isClear, typed)
        }
        // A text to it still asks, as to any hidden chat.
        XCTAssertTrue(try hidden("(555) 010-7070").mayHide("+15550107070"))
        XCTAssertFalse(try hidden("(555) 010-7070").mayHide("+15550100001"))
    }

    func testANameHidesEveryChatItCouldMean() throws {
        let sam = ["any;-;+15550100001", "any;-;sam@example.com"]
        for typed in ["Sam Rivera", "sam rivera", "Sam 555-010-0001"] { try hides(typed, sam) }
        try hides("jose alvarez", ["any;-;+15550100002"])
        try hides("ski trip", ["any;+;chat900"])
        try hides("Jean Dupont", ["any;-;+33612345678"])
        // Contacts shows this number as Sam's.
        try hides("Diane Wood", ["any;-;+15550100001"])
        // By part of a name, or more than it: hidden, and the owner is told.
        for typed in ["rivera", "Dr. Sam Rivera", "Sam Rivera (work)", "Rivera, Sam"] { try hides(typed, sam, guess: true) }
        try hides("ski", ["any;+;chat900"], guess: true)
        try hides("555-010-0001 and José Álvarez", ["any;-;+15550100001", "any;-;+15550100002"], guess: true)
        try hides("Sam", sam + ["any;+;chat901"], guess: true)
        try hides("Sam Rivera and José Álvarez", sam + ["any;-;+15550100002"], guess: true)
        // A name that lists several is one name when somebody has it.
        try DatabaseQueue(path: sandbox.dbPath).write { try $0.execute(sql: "UPDATE chat SET display_name = 'Sam and Jean' WHERE guid = 'any;+;chat901'") }
        try hides("sam and jean", ["any;+;chat901"])
        // Someone in Contacts with no conversation yet.
        try hides("Alex Kim", [])
        XCTAssertTrue(try hidden("Alex Kim").mayHide("+15550100555"))
        XCTAssertFalse(try hidden("Alex Kim").mayHide("+15550100001"))
    }

    func testWhatFitsNobodyIsNotPassedOver() throws {
        for typed in ["Dr. Osei", "patients", "Pat Noone", "AMAZON", "2024-2025 team", "2025", "2024-2025", "555-9999", "*", "\u{2764}\u{fe0f}", "Face-Bead-Cafe-Bed-Abed-Cafe"] {
            XCTAssertEqual(try read(typed).chats, [], typed)
            XCTAssertFalse(try read(typed).isClear, typed)
            XCTAssertTrue(try hidden(typed).mayHide("+15550100001"), typed)
        }
        // One that is known does not settle the other.
        for typed in ["555-010-0001, Dr. Osei", "Sam Rivera and Dr. Osei", "555-010-0001 & patients"] {
            XCTAssertTrue(try read(typed).chats.contains("any;-;+15550100001"), typed)
            XCTAssertFalse(try read(typed).isClear, typed)
        }
        XCTAssertFalse(try read("555-010-0001 and José Álvarez", noContacts: true).isClear)
        // The start of another name hides that one too, and settles nothing.
        XCTAssertEqual(try read("all").chats, ["any;-;+15550100002"])
        XCTAssertFalse(try read("all").isClear)
        XCTAssertFalse(try read("Sam Rivera", noContacts: true).isClear)
        XCTAssertTrue(try read("Ski Trip", noContacts: true).isClear, "a group's name is in Messages")
        XCTAssertFalse(try read("Ski", noContacts: true).isClear)
    }

    /// A number typed with a + and no country code may stand for a longer one, unless it is there itself.
    func testANumberThatIsThereIsThatOne() throws {
        try DatabaseQueue(path: sandbox.dbPath).write { db in
            try db.execute(sql: "INSERT INTO chat (guid, chat_identifier, style) VALUES ('any;-;+4792345678', '+4792345678', 45), ('any;-;+14792345678', '+14792345678', 45)")
        }
        for typed in ["+4792345678", "any;-;+4792345678"] { try hides(typed, ["any;-;+4792345678"]) }
        try hides("479 234 5678", ["any;-;+4792345678", "any;-;+14792345678"], guess: true)
    }

    func testContactsIsReadOnlyForAName() throws {
        _ = try db.hidden(["(555) 010-0001", "any;+;chat900", "sam@example.com", "iMessage;-;groupA"]) { _ in
            XCTFail("Contacts was read")
            return nil
        }
    }

    // MARK: - After an update from 3.1

    private func config(_ entries: [String], more: String = "") throws {
        let list = try XCTUnwrap(String(data: JSONEncoder().encode(entries), encoding: .utf8))
        try sandbox.writeConfig("{\"resolveContacts\":false,\"messages\":{\"excludedThreads\":\(list)\(more)}}")
    }

    private func act(as caller: CallerIdentity?) {
        if let caller { setenv(CallerIdentity.environmentKey, caller.id, 1) } else { unsetenv(CallerIdentity.environmentKey) }
    }

    private func listed() async throws -> Set<String> {
        var cmd = try MessagesCommand.List.parse(["--since-hours", "1000000", "--no-contacts"])
        let result = try await cmd.execute()
        return try Set(XCTUnwrap(result.payload as? [MessageConversation]).map(\.id))
    }

    private func found(_ query: String) async throws -> [String] {
        var cmd = try MessagesCommand.Search.parse([query, "--since-hours", "1000000", "--no-contacts"])
        let result = try await cmd.execute()
        return try XCTUnwrap(result.payload as? MessagesSearchResult).matches.map(\.id)
    }

    private func code(_ body: () async throws -> Any) async -> String? {
        do { _ = try await body(); return nil } catch { return agentErrorCode(for: error) }
    }

    func testAnOldEntryHidesTheChatFromEveryReadAndText() async throws {
        let others = Set(Self.chats).subtracting(["any;-;+15550100001"])
        for typed in ["(555) 010-0001", "5550100001"] {
            try config([typed])
            for caller in [nil, CallerIdentity.local] {
                act(as: caller)
                let seen = try await listed()
                XCTAssertEqual(seen, others, typed)
                let match = try await found("words number 1")
                XCTAssertEqual(match, [], typed)
                for id in ["any;-;+15550100001", "+15550100001"] {
                    let refused = await code { var cmd = try MessagesCommand.Show.parse([id, "--no-contacts"]); return try await cmd.execute() }
                    XCTAssertEqual(refused, "conversation_excluded", "\(typed) \(id)")
                }
            }
            XCTAssertTrue(MessagesCommand.isHidden("+15550100001"), typed)
            XCTAssertFalse(MessagesCommand.isHidden("+15550100002"), typed)
            XCTAssertNil(try MessagesCommand.recipient("+15550100001").chat, "a hidden conversation looks like none")
        }
    }

    /// An agent with chats of its own does not get a hidden one, and a number typed
    /// loosely on a list of what it may read opens nothing.
    func testAnAgentsOwnListIsNotReadLoosely() async throws {
        act(as: .local)
        try config(["(555) 010-0001"], more: ",\"visibleToAgents\":[\"+15550100001\",\"+15550100002\"]")
        var seen = try await listed()
        XCTAssertEqual(seen, ["any;-;+15550100002"])
        try config([], more: ",\"visibleToAgents\":[\"(555) 010-0001\",\"5550100002\"]")
        seen = try await listed()
        XCTAssertEqual(seen, [])
    }

    func testAnEntryNobodyCanMatchKeepsAgentsOutUntilItIsSettled() async throws {
        try config(["Dr. Osei"])
        act(as: .local)
        for read in [
            { try await self.listed() as Any }, { try await self.found("words") },
            { var cmd = try MessagesCommand.Show.parse(["any;-;+15550100002", "--no-contacts"]); return try await cmd.execute() },
        ] as [() async throws -> Any] {
            let refused = await code(read)
            XCTAssertEqual(refused, "hidden_entry_unclear")
        }
        XCTAssertTrue(MessagesCommand.isHidden("+15550100002"), "a text asks")
        // Conversations the owner named for agents stay open to them, as in 3.1.
        try config(["Dr. Osei"], more: ",\"visibleToAgents\":[\"+15550100002\"]")
        let named = try await listed()
        XCTAssertEqual(named, ["any;-;+15550100002"])
        act(as: nil)
        let own = try await listed()
        XCTAssertEqual(own.count, Self.chats.count)
        // Taking it off settles it.
        try config(["Dr. Osei"])
        var remove = try MessagesCommand.ExcludeRemove.parse(["Dr. Osei"])
        let answer = try await remove.execute()
        let result = try XCTUnwrap(answer.payload as? MessagesExcludeResult)
        XCTAssertEqual(result.threads, [])
        act(as: .local)
        let again = try await listed()
        XCTAssertEqual(again.count, Self.chats.count)
    }

    // MARK: - Showing one again, and saying what is hidden

    private func removed(_ typed: String) async throws -> (left: [String], warnings: [String]) {
        var cmd = try MessagesCommand.ExcludeRemove.parse([typed])
        let result = try await cmd.execute()
        return try (XCTUnwrap(result.payload as? MessagesExcludeResult).threads, result.warnings ?? [])
    }

    func testShowingOneAgainTakesOffTheOldEntry() async throws {
        for typed in ["555.010.0001", "any;-;+15550100001", "(555) 010-0001"] {
            try config(["(555) 010-0001", "chat900"])
            let after = try await removed(typed)
            XCTAssertEqual(after.left, ["chat900"], typed)
            XCTAssertEqual(after.warnings, [], typed)
        }
        let seen = try await listed()
        XCTAssertTrue(seen.contains("any;-;+15550100001"))
    }

    func testShowingOneAgainKeepsTheOthersOfAnEntryHidden() async throws {
        try config(["555-010-0001, 555-010-0002"])
        let after = try await removed("(555) 010-0001")
        XCTAssertEqual(after.left, ["any;-;+15550100002"])
        // Named as it stands on the list, the entry goes, and one that hides the same chat stays.
        try config(["555-010-0001, 555-010-0002", "+15550100001"])
        let whole = try await removed("555-010-0001, 555-010-0002")
        XCTAssertEqual(whole.left, ["+15550100001"])
        XCTAssertTrue(whole.warnings.first?.contains("still hidden") == true, "\(whole.warnings)")
        // A plain number means the chat, so every entry for it goes.
        try config(["+15550100001", "(555) 010-0001"])
        let plain = try await removed("+15550100001")
        XCTAssertEqual(plain.left, [])
        // The number with no conversation yet stays.
        try config(["555-010-0001, 555-010-7070"])
        let later = try await removed("+15550100001")
        XCTAssertEqual(later.left.map { $0.filter(\.isNumber) }, ["5550107070"])
        // A name goes back as the numbers of whoever else it means, never as the name.
        contacts = []
        try config(["(555) 010-0001, 010-0002"])
        let other = try await removed("(555) 010-0002")
        XCTAssertEqual(other.left, ["any;-;+15550100001"])
        // Part of an entry nobody can match cannot be taken off alone, which would let agents read again.
        try config(["Ski"])
        let kept = await code { try await self.removed("chat900") }
        XCTAssertEqual(kept, "hidden_entry_unclear")
    }

    func testTheOwnersFormSaysEverythingARemovalShows() throws {
        try config(["010-0001, 010-0002"])
        let who = MessagesCommand.whoIsHidden("010-0001, 010-0002")
        XCTAssertTrue(who.contains("+15550100001") && who.contains("+15550100002"), who)
        try config(["Dr. Osei"])
        XCTAssertTrue(MessagesCommand.whoIsHidden("Dr. Osei").contains("every conversation"), MessagesCommand.whoIsHidden("Dr. Osei"))
    }

    func testAnAgentWithItsOwnListIsNotToldWhomAnEntryMeans() async throws {
        try config(["(555) 010-0001", "Dr. Osei"], more: ",\"visibleToAgents\":[\"+15550100001\"]")
        act(as: .local)
        var cmd = try MessagesCommand.ExcludeList.parse([])
        let answer = try await cmd.execute()
        XCTAssertEqual(try XCTUnwrap(answer.payload as? MessagesExcludeResult).threads, ["any;-;+15550100001"])
        XCTAssertNil(answer.warnings)
    }

    /// An entry that only may mean it can be taken off later, and would then show it.
    func testAChatHiddenByAGuessCanBeHiddenByName() async throws {
        try config(["010-0001, 010-0002"])
        var add = try MessagesCommand.ExcludeAdd.parse(["(555) 010-0001"])
        let answer = try await add.execute()
        XCTAssertEqual(try XCTUnwrap(answer.payload as? MessagesExcludeResult).threads, ["010-0001, 010-0002", "any;-;+15550100001"])
    }

    func testHidingItAgainAddsNothing() async throws {
        try config(["(555) 010-0001"])
        var add = try MessagesCommand.ExcludeAdd.parse(["555-010-0001"])
        let answer = try await add.execute()
        let result = try XCTUnwrap(answer.payload as? MessagesExcludeResult)
        XCTAssertEqual(result.threads, ["(555) 010-0001"])
    }

    func testTheListAndDoctorSayWhatIsUnsure() async throws {
        func warnings() async throws -> [String] {
            var cmd = try MessagesCommand.ExcludeList.parse([])
            return try await cmd.execute().warnings ?? []
        }
        try config(["(555) 010-0001", "+15550107070"])
        var said = try await warnings()
        XCTAssertEqual(said, [])
        XCTAssertEqual(checkMessagesAccess().detail, "database readable; agents on this Mac read every conversation except 2 you hid")
        try config(["555-010-0001, 555-010-0002"])
        said = try await warnings()
        XCTAssertEqual(said.count, 1)
        XCTAssertTrue(said.first?.contains("+15550100001") == true && said.first?.contains("+15550100002") == true, "\(said)")
        XCTAssertEqual(checkMessagesAccess().status, .ok)
        XCTAssertTrue(checkMessagesAccess().detail.contains("could mean someone else too"), checkMessagesAccess().detail)
        act(as: .local)
        said = try await warnings()
        XCTAssertEqual(said, [], "an agent is not told whom an entry hides")
        try config(["Dr. Osei"])
        for caller in [nil, CallerIdentity.local] {
            act(as: caller)
            said = try await warnings()
            XCTAssertTrue(said.first?.contains("\"Dr. Osei\"") == true, "\(said)")
        }
        let check = checkMessagesAccess()
        XCTAssertEqual(check.status, .fail)
        XCTAssertFalse(check.detail.contains("Osei"))
        XCTAssertEqual(check.remediation?.shellCommand, "pippin messages exclude list")
    }
}
