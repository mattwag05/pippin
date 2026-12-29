import CoreData
import GRDB
@testable import PippinLib
import XCTest

/// `memos delete` edits a store Voice Memos owns (RC-05), and must leave the
/// recording recoverable in the app (pippin-nx7d). Every test here runs against
/// a scratch Core Data store in a temp directory; none touches the real store
/// or the real app state.
final class MemosDeleteTests: XCTestCase {
    private var workDir = ""
    private var dbPath: String {
        (workDir as NSString).appendingPathComponent("CloudRecordings.db")
    }

    private let memoId = "ABCD1234-5678-90EF-ABCD-1234567890EF"
    private let otherId = "ABCD9999-0000-0000-0000-000000000002"

    /// Voice Memos' `CloudRecording` entity, cut down to the columns Pippin reads.
    private static func fixtureModel(extraAttribute: String? = nil) -> NSManagedObjectModel {
        let entity = NSEntityDescription()
        entity.name = "CloudRecording"
        entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let columns: [(String, NSAttributeType)] = [
            ("uniqueID", .stringAttributeType), ("customLabelForSorting", .stringAttributeType),
            ("path", .stringAttributeType), ("duration", .doubleAttributeType),
            ("date", .dateAttributeType), ("evictionDate", .dateAttributeType),
        ] + (extraAttribute.map { [($0, .stringAttributeType)] } ?? [])
        entity.properties = columns.map { name, type in
            let attribute = NSAttributeDescription()
            attribute.name = name
            attribute.attributeType = type
            attribute.isOptional = true
            return attribute
        }
        let model = NSManagedObjectModel()
        model.entities = [entity]
        model.setEntities([entity], forConfigurationName: "Cloud")
        return model
    }

    /// Run `body` in a Core Data context on the store at `path`, opened the way Voice Memos opens it.
    private func withContext<T>(
        _ model: NSManagedObjectModel, at path: String, _ body: (NSManagedObjectContext) throws -> T
    ) throws -> T {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: "Cloud", at: URL(fileURLWithPath: path),
            options: [NSPersistentHistoryTrackingKey: true]
        )
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return try context.performAndWait { try body(context) }
    }

    private func recording(_ id: String, _ file: String, in context: NSManagedObjectContext) -> NSManagedObject {
        let row = NSEntityDescription.insertNewObject(forEntityName: "CloudRecording", into: context)
        row.setValuesForKeys([
            "uniqueID": id, "customLabelForSorting": "Memo", "path": file, "duration": 1.0,
            "date": Date(timeIntervalSinceReferenceDate: 725_846_400),
        ])
        return row
    }

    override func setUpWithError() throws {
        workDir = NSTemporaryDirectory() + "pippin-memos-delete-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
        try withContext(Self.fixtureModel(), at: dbPath) { context in
            _ = recording(memoId, "one.m4a", in: context)
            _ = recording(otherId, "two.m4a", in: context)
            try context.save()
        }
        for file in ["one.m4a", "two.m4a"] {
            XCTAssertTrue(FileManager.default.createFile(atPath: audioPath(file), contents: Data(file.utf8)))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: workDir)
    }

    private func audioPath(_ file: String) -> String {
        (workDir as NSString).appendingPathComponent(file)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    private func rowIds() throws -> Set<String> {
        try Set(DatabaseQueue(path: dbPath).read { db in
            try String.fetchAll(db, sql: "SELECT ZUNIQUEID FROM ZCLOUDRECORDING")
        })
    }

    /// Every column of a recording except Core Data's own version counter.
    private func columns(of id: String, at path: String? = nil) throws -> [String: DatabaseValue] {
        let row = try XCTUnwrap(DatabaseQueue(path: path ?? dbPath).read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM ZCLOUDRECORDING WHERE ZUNIQUEID = ?", arguments: [id])
        })
        return Dictionary(uniqueKeysWithValues: row.filter { $0.0 != "Z_OPT" }.map { ($0.0, $0.1) })
    }

    private func listedIds() throws -> [String] {
        try VoiceMemosDB(dbPath: dbPath).listMemos().map(\.id)
    }

    private func delete(_ id: String, isAppRunning: Bool = false, now: Date = Date()) throws {
        try VoiceMemosDB.deleteMemo(id: id, dbPath: dbPath, isAppRunning: { isAppRunning }, now: now)
    }

    /// A failed delete must leave both recordings listed and every column as it was.
    private func assertDeleteFailsChangingNothing(
        _ code: String, _ id: String? = nil, file: StaticString = #filePath, line: UInt = #line,
        _ body: () throws -> Void
    ) throws {
        let id = id ?? memoId
        let before = try columns(of: id)
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual(agentErrorCode(for: error), code, "\(error)", file: file, line: line)
        }
        XCTAssertEqual(try columns(of: id), before, file: file, line: line)
        XCTAssertEqual(try rowIds(), [memoId, otherId], file: file, line: line)
        XCTAssertTrue(exists(audioPath("one.m4a")), file: file, line: line)
    }

    // MARK: - Lookup

    func testWildcardIdsMatchNothing() throws {
        let db = try VoiceMemosDB(dbPath: dbPath)
        // `%` matched every row, so with one recording `memos delete %`
        // deleted it; `_` matched any single character.
        for id in ["%", "ABCD1234%", "_BCD1234", "ABCD____", ""] {
            XCTAssertNil(try db.getMemoByPrefix(id: id), "'\(id)' must not resolve")
        }
        try DatabaseQueue(path: dbPath).write { db in
            try db.execute(sql: "DELETE FROM ZCLOUDRECORDING WHERE ZUNIQUEID = ?", arguments: [otherId])
        }
        XCTAssertNil(try db.getMemoByPrefix(id: "%"), "a single recording must not be reachable by wildcard")
    }

    func testPrefixLookupStillWorksAndAmbiguityIsAnError() throws {
        let db = try VoiceMemosDB(dbPath: dbPath)
        XCTAssertEqual(try db.getMemoByPrefix(id: "ABCD1234")?.id, memoId)
        XCTAssertEqual(try db.getMemoByPrefix(id: "abcd1234")?.id, memoId, "hex case still folds")
        XCTAssertEqual(try db.getMemoByPrefix(id: memoId)?.id, memoId)
        XCTAssertThrowsError(try db.getMemoByPrefix(id: "ABCD")) { error in
            guard case let VoiceMemosError.ambiguousId(_, matches) = error else {
                return XCTFail("Expected ambiguousId, got \(error)")
            }
            XCTAssertEqual(matches.count, 2)
        }
    }

    func testEscapeLikeLeavesNoLiveWildcard() {
        XCTAssertEqual(VoiceMemosDB.escapeLike(#"a%b_c\d"#), #"a\%b\_c\\d"#)
    }

    // MARK: - Delete

    func testDeleteKeepsTheRecordingAndMarksItRecentlyDeleted() throws {
        let before = try columns(of: memoId)
        let otherBefore = try columns(of: otherId)
        let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
        try delete(memoId, now: now)

        var expected = before
        expected["ZEVICTIONDATE"] = 820_000_000.0.databaseValue
        XCTAssertEqual(try columns(of: memoId), expected, "only the deletion date may change")
        XCTAssertEqual(try columns(of: otherId), otherBefore, "the other recording is untouched")
        XCTAssertEqual(
            FileManager.default.contents(atPath: audioPath("one.m4a")), Data("one.m4a".utf8),
            "the audio must stay where the app recovers it from"
        )
        XCTAssertEqual(try listedIds(), [otherId])
        XCTAssertEqual(try VoiceMemosDB(dbPath: dbPath).getMemo(id: memoId)?.isEvicted, true)
    }

    /// Recover in the app clears the date, so nothing else may be needed to get the recording back.
    func testClearingTheDateBringsTheRecordingBackWhole() throws {
        let before = try columns(of: memoId)
        try delete(memoId)
        XCTAssertEqual(try listedIds(), [otherId])
        try withContext(Self.fixtureModel(), at: dbPath) { context in
            let request = NSFetchRequest<NSManagedObject>(entityName: "CloudRecording")
            request.predicate = NSPredicate(format: "evictionDate != nil")
            let deleted = try context.fetch(request)
            XCTAssertEqual(deleted.count, 1)
            deleted.first?.setValue(nil, forKey: "evictionDate")
            try context.save()
        }
        XCTAssertEqual(try columns(of: memoId), before)
        XCTAssertEqual(try Set(listedIds()), [memoId, otherId])
    }

    /// iCloud sync learns of a change from Core Data's history. The SQL delete
    /// this replaced left none, so other devices were never told.
    func testDeleteIsRecordedInTheStoresChangeHistory() throws {
        try delete(memoId)
        let updates = try withContext(Self.fixtureModel(), at: dbPath) { context -> [[String]] in
            let request = NSPersistentHistoryChangeRequest.fetchHistory(after: .distantPast)
            request.resultType = .transactionsAndChanges
            let result = try XCTUnwrap(context.execute(request) as? NSPersistentHistoryResult)
            let transactions = try XCTUnwrap(result.result as? [NSPersistentHistoryTransaction])
            return transactions.filter { $0.author == "pippin" }.flatMap { $0.changes ?? [] }.map { change in
                XCTAssertEqual(change.changeType, .update)
                return (change.updatedProperties ?? []).map(\.name)
            }
        }
        XCTAssertEqual(updates, [["evictionDate"]])
    }

    func testDeleteRefusesWhileVoiceMemosIsRunning() throws {
        try assertDeleteFailsChangingNothing("voice_memos_running") { try delete(memoId, isAppRunning: true) }
        XCTAssertNotNil(VoiceMemosError.voiceMemosRunning.nextStep.humanAction)
    }

    /// Deleting again must neither purge the recording nor restart its 30 days.
    func testDeleteRefusesARecordingAlreadyInRecentlyDeleted() throws {
        try delete(memoId, now: Date(timeIntervalSinceReferenceDate: 820_000_000))
        try assertDeleteFailsChangingNothing("memo_in_trash") { try delete(memoId) }
    }

    func testDeleteRefusesWhenTheStoresModelIsMissing() throws {
        try DatabaseQueue(path: dbPath).write { try $0.execute(sql: "DELETE FROM Z_MODELCACHE") }
        try assertDeleteFailsChangingNothing("delete_failed") { try delete(memoId) }
    }

    /// A model that differs from the store's must fail, never migrate Voice Memos' store.
    func testDeleteNeverMigratesTheStore() throws {
        let newer = (workDir as NSString).appendingPathComponent("Newer.db")
        try withContext(Self.fixtureModel(extraAttribute: "addedLater"), at: newer) { _ in }
        let model = try XCTUnwrap(DatabaseQueue(path: newer).read { try Data.fetchOne($0, sql: "SELECT Z_CONTENT FROM Z_MODELCACHE") })
        try DatabaseQueue(path: dbPath).write { try $0.execute(sql: "UPDATE Z_MODELCACHE SET Z_CONTENT = ?", arguments: [model]) }
        XCTAssertNotNil(
            VoiceMemosStore.model(ofStoreAt: URL(fileURLWithPath: dbPath))?
                .entitiesByName["CloudRecording"]?.attributesByName["addedLater"],
            "the store must offer the newer model, or this proves nothing"
        )
        try assertDeleteFailsChangingNothing("delete_failed") { try delete(memoId) }
        XCTAssertNil(try columns(of: memoId)["ZADDEDLATER"])
    }

    func testAFailedSaveChangesNothing() throws {
        try DatabaseQueue(path: dbPath).write { db in
            try db.execute(sql: """
            CREATE TRIGGER block_update BEFORE UPDATE ON ZCLOUDRECORDING
            BEGIN SELECT RAISE(ABORT, 'blocked'); END;
            """)
        }
        try assertDeleteFailsChangingNothing("delete_failed") { try delete(memoId) }
    }

    /// A recording not downloaded yet has no path. An empty path resolves to the
    /// recordings folder itself, so a delete that touched files could remove it all.
    func testDeleteWorksWhenTheAudioIsNotOnThisMac() throws {
        try DatabaseQueue(path: dbPath).write { db in
            try db.execute(sql: "UPDATE ZCLOUDRECORDING SET ZPATH = NULL WHERE ZUNIQUEID = ?", arguments: [memoId])
        }
        try delete(memoId)
        XCTAssertEqual(try rowIds(), [memoId, otherId])
        XCTAssertEqual(try listedIds(), [otherId])
        XCTAssertTrue(exists(audioPath("one.m4a")) && exists(audioPath("two.m4a")))
    }

    func testDeleteOfAnUnknownIdChangesNothing() throws {
        try assertDeleteFailsChangingNothing("memo_not_found") { try delete("%") }
    }

    /// A store made with the model macOS ships, changed in code the way Voice
    /// Memos changes it. Catches an Apple rename of anything the delete relies
    /// on. A recording in a folder must keep it (that store's triggers broke the
    /// old SQL delete, pippin-3ljg).
    func testDeleteWorksOnAStoreMadeWithVoiceMemosOwnModel() throws {
        let shipped = "/System/iOSSupport/System/Library/PrivateFrameworks/VoiceMemos.framework/Resources/VoiceMemos.momd"
        guard let model = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: shipped))?.copy() as? NSManagedObjectModel else {
            throw XCTSkip("Voice Memos' data model is not on this Mac")
        }
        for entity in model.entities {
            entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        }
        let audio = try XCTUnwrap(model.entitiesByName["CloudRecording"]?.attributesByName["audioFuture"])
        if audio.responds(to: NSSelectorFromString("setIsFileBackedFuture:")) {
            audio.setValue(true, forKey: "isFileBackedFuture")
        }
        let path = (workDir as NSString).appendingPathComponent("System.db")
        try withContext(model, at: path) { context in
            let folder = NSEntityDescription.insertNewObject(forEntityName: "Folder", into: context)
            folder.setValue("FOLDER-1", forKey: "uuid")
            recording(memoId, "one.m4a", in: context).setValue(folder, forKey: "folder")
            try context.save()
        }
        let before = try columns(of: memoId, at: path)
        XCTAssertFalse(try XCTUnwrap(before["ZFOLDER"]).isNull)
        try VoiceMemosDB.deleteMemo(
            id: memoId, dbPath: path, isAppRunning: { false }, now: Date(timeIntervalSinceReferenceDate: 820_000_000)
        )
        var expected = before
        expected["ZEVICTIONDATE"] = 820_000_000.0.databaseValue
        XCTAssertEqual(try columns(of: memoId, at: path), expected)
    }

    // MARK: - CLI and MCP surface

    func testDryRunNeedsNoForceAndDeleteStillDoes() throws {
        XCTAssertTrue(try MemosCommand.Delete.parse([memoId, "--dry-run"]).dryRun)
        XCTAssertNoThrow(try MemosCommand.Delete.parse([memoId, "--force"]))
        XCTAssertThrowsError(try MemosCommand.Delete.parse([memoId]))
    }

    func testMCPDeleteGate() throws {
        let tool = try XCTUnwrap(MCPToolRegistry.tool(named: "memos_delete"))
        let dry = try tool.buildArgs(.object(["id": .string(memoId), "confirm": .bool(false), "dryRun": .bool(true)]))
        XCTAssertTrue(dry.contains("--dry-run"))
        XCTAssertFalse(dry.contains("--force"), "a dry run must never carry the delete confirmation")
        let real = try tool.buildArgs(.object(["id": .string(memoId), "confirm": .bool(true)]))
        XCTAssertTrue(real.contains("--force"))
        XCTAssertFalse(real.contains("--dry-run"))
        XCTAssertThrowsError(try tool.buildArgs(.object(["id": .string(memoId), "confirm": .bool(false)])))
    }

    /// A read that lands while another process holds the store's lock waits for it
    /// instead of failing at once (one of 8 parallel memos.list calls failed, 2026-11-10).
    func testReadWaitsOutABriefLockOnTheStore() throws {
        let writer = try DatabaseQueue(path: dbPath)
        let locked = DispatchSemaphore(value: 0)
        let released = expectation(description: "lock released")
        DispatchQueue.global().async {
            try? writer.inDatabase { db in
                try db.execute(sql: "BEGIN EXCLUSIVE")
                locked.signal()
                Thread.sleep(forTimeInterval: 0.3)
                try db.execute(sql: "COMMIT")
            }
            released.fulfill()
        }
        locked.wait()
        let memos = try VoiceMemosDB(dbPath: dbPath).listMemos()
        XCTAssertEqual(memos.count, 2)
        wait(for: [released], timeout: 5)
    }
}
