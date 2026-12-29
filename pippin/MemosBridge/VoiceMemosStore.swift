import CoreData
import Foundation

/// The one write Pippin makes to Voice Memos' store: moving a recording to
/// Recently Deleted, the way the app does it.
///
/// Voice Memos has no scripting interface. Its own delete sets the recording's
/// `evictionDate` to now and changes nothing else: the row, its folder and the
/// audio file stay, and the app removes them once that date is older than its
/// Recently Deleted setting (30 days by default). Recover in the app clears the
/// date again.
///
/// The write goes through Core Data, not SQL. iCloud sync reads Core Data's
/// change history to learn what changed, and an SQL statement leaves no history,
/// so the deletion would stay on this Mac only.
enum VoiceMemosStore {
    static let entityName = "CloudRecording"
    static let idKey = "uniqueID"
    static let deletedDateKey = "evictionDate"
    /// The model configuration Voice Memos opens `CloudRecordings.db` with.
    static let configuration = "Cloud"

    /// The exact data model the store was made with, from the copy Core Data keeps
    /// inside every SQLite store. Nil when it cannot be read.
    ///
    /// The model file macOS ships does not work: Voice Memos changes it in code
    /// before it opens the store, so Core Data refuses the unchanged file as a
    /// different version. The reader is not in Core Data's public headers, so its
    /// absence is handled like an unreadable model.
    static func model(ofStoreAt storeURL: URL) -> NSManagedObjectModel? {
        let selector = NSSelectorFromString("cachedModelForPersistentStoreAtURL:options:error:")
        guard let method = class_getClassMethod(NSPersistentStoreCoordinator.self, selector) else { return nil }
        typealias Reader = @convention(c) (
            AnyClass, Selector, NSURL, NSDictionary?, UnsafeMutablePointer<NSError?>?
        ) -> Unmanaged<AnyObject>?
        let read = unsafeBitCast(method_getImplementation(method), to: Reader.self)
        let cached = read(NSPersistentStoreCoordinator.self, selector, storeURL as NSURL, nil, nil)?.takeUnretainedValue()
        // A loaded model may be locked against edits (Core Data raises); its copy is not.
        guard let model = (cached as? NSManagedObjectModel)?.copy() as? NSManagedObjectModel else { return nil }
        // The model names classes that exist only inside Voice Memos.
        for entity in model.entities {
            entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        }
        return model
    }

    /// Mark one recording as deleted at `date`. Throws `deleteFailed` with
    /// nothing changed when the store cannot be written safely.
    static func moveToRecentlyDeleted(id: String, storeURL: URL, date: Date) throws {
        func fail(_ reason: String) -> VoiceMemosError {
            .deleteFailed("\(reason); nothing was changed.")
        }
        guard let model = model(ofStoreAt: storeURL),
              let attributes = model.entitiesByName[entityName]?.attributesByName,
              attributes[idKey] != nil, attributes[deletedDateKey] != nil
        else {
            throw fail("the Voice Memos store's data model could not be read or is not one Pippin knows")
        }

        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store: NSPersistentStore
        do {
            store = try coordinator.addPersistentStore(
                ofType: NSSQLiteStoreType, configurationName: configuration, at: storeURL,
                options: [
                    // As the app opens it: record history for iCloud sync, and tell the app's service.
                    NSPersistentHistoryTrackingKey: true,
                    NSPersistentStoreRemoteChangeNotificationPostOptionKey: true,
                    // Never migrate a store that belongs to Voice Memos; a mismatch is an error.
                    NSMigratePersistentStoresAutomaticallyOption: false,
                    NSInferMappingModelAutomaticallyOption: false,
                ]
            )
        } catch {
            throw fail("could not open the Voice Memos store for writing (\(error.localizedDescription))")
        }
        defer { try? coordinator.remove(store) }

        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        context.transactionAuthor = "pippin"
        try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
            request.predicate = NSPredicate(format: "%K == %@", idKey, id)
            do {
                let matches = try context.fetch(request)
                guard let recording = matches.first else { throw VoiceMemosError.memoNotFound(id) }
                guard matches.count == 1 else { throw fail("\(matches.count) recordings share the ID \(id)") }
                guard recording.value(forKey: deletedDateKey) == nil else { throw VoiceMemosError.memoInTrash(id) }
                recording.setValue(date, forKey: deletedDateKey)
                try context.save()
            } catch let error as VoiceMemosError {
                throw error
            } catch {
                throw fail("could not update the recording (\(error.localizedDescription))")
            }
        }
    }
}
