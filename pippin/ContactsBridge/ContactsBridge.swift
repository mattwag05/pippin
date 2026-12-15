import Contacts
import Foundation

public enum ContactsBridge {
    // MARK: - Soft timeout

    /// Outcome of a Contacts-framework enumeration that may hit a wall-clock
    /// soft timeout. Shared with `NotesBridge.Outcome` via `BridgeOutcome<T>`.
    /// Results are built directly in Swift here (the shared type's `Decodable`
    /// conformance is conditional on `T: Decodable` and never exercised on this
    /// path). Only the bridge constructs these; callers read `results` /
    /// `timedOut`.
    public typealias Outcome<T> = BridgeOutcome<T>

    /// Independent recount of the store used by the coverage audit
    /// (pippin-6lmu). Identifier-only fetch, so it is cheap. Counts the same
    /// unified-contact basis the enumerate walk visits. Returns nil when the
    /// recount itself fails.
    static func unifiedStoreCount(_ store: CNContactStore) -> Int? {
        let keys = [CNContactIdentifierKey as CNKeyDescriptor]
        guard let rows = try? store.unifiedContacts(matching: NSPredicate(value: true), keysToFetch: keys) else {
            return nil
        }
        return rows.count
    }

    /// Pure coverage seam (pippin-6lmu): a walk that finished without hitting
    /// its deadline still only proved it scanned the store when an independent
    /// recount agrees with the number of cards it visited. Swift imports
    /// `enumerateContacts` as `throws` + `Void`, discarding the ObjC flag that
    /// said whether the enumeration ran to completion, so the count is the
    /// only completion signal available. `covered` is nil when the recount
    /// failed: that also fails closed.
    static func walkCoveredStore(visited: Int, covered: Int?) -> Bool {
        guard let covered else { return false }
        return visited == covered
    }

    /// Completes a walk outcome with the coverage audit (pippin-6lmu). A walk
    /// that hit its deadline is already partial. A walk that finished claims
    /// completeness only when the recount agrees, so a store that stops the
    /// enumeration early without the deadline firing can no longer serialize
    /// as a complete — possibly empty — result.
    static func auditedOutcome(
        results: [ContactInfo], visited: Int, timedOut: Bool, store: CNContactStore
    ) -> Outcome<[ContactInfo]> {
        if timedOut {
            return Outcome(results: results, timedOut: true)
        }
        let covered = walkCoveredStore(visited: visited, covered: unifiedStoreCount(store))
        return Outcome(results: results, timedOut: !covered)
    }

    // MARK: - Authorization

    public static func authorizationStatus() -> CNAuthorizationStatus {
        CNContactStore.authorizationStatus(for: .contacts)
    }

    // MARK: - List

    /// List all contacts, optionally filtered by group name.
    /// When `fields` is nil, returns minimal fields (id, fullName, primary email, primary phone).
    ///
    /// Group-filtered queries use `unifiedContacts(matching:)` which the
    /// Contacts framework bounds itself, so `Outcome.timedOut` is always
    /// false on that branch. Un-grouped queries enumerate the full store
    /// client-side, honor `softTimeoutMs`, and audit a completed walk
    /// against a store recount so a silently shortened scan reports
    /// partial (pippin-6lmu).
    public static func listContacts(
        group: String? = nil,
        fields: [String]? = nil,
        softTimeoutMs: Int = SoftTimeout.defaultMs
    ) throws -> Outcome<[ContactInfo]> {
        let store = CNContactStore()
        try checkAuthorization(store: store)

        let keysToFetch = keysForFields(fields)

        if let groupName = group {
            let groups = try store.groups(matching: nil)
            guard let matchedGroup = groups.first(where: { $0.name == groupName }) else {
                throw ContactsBridgeError.groupNotFound(groupName)
            }
            let predicate = CNContact.predicateForContactsInGroup(
                withIdentifier: matchedGroup.identifier
            )
            let contacts = try store.unifiedContacts(matching: predicate, keysToFetch: keysToFetch)
            return Outcome(results: contacts.map { convert($0, fields: fields) }, timedOut: false)
        } else {
            var results: [ContactInfo] = []
            var timedOut = false
            let deadline = Date().addingTimeInterval(
                TimeInterval(SoftTimeout.clamp(softTimeoutMs)) / 1000.0
            )
            let request = CNContactFetchRequest(keysToFetch: keysToFetch)
            try store.enumerateContacts(with: request) { contact, stop in
                if Date() >= deadline {
                    timedOut = true
                    stop.pointee = true
                    return
                }
                results.append(convert(contact, fields: fields))
            }
            // Every visited card is appended here, so the result count is the
            // walk count; audit it like the search walks (pippin-6lmu).
            return auditedOutcome(results: results, visited: results.count, timedOut: timedOut, store: store)
        }
    }

    // MARK: - Search

    /// Search contacts by name substring.
    public static func searchByName(
        _ query: String,
        fields: [String]? = nil
    ) throws -> [ContactInfo] {
        let store = CNContactStore()
        try checkAuthorization(store: store)

        let keysToFetch = keysForFields(fields)
        let predicate = CNContact.predicateForContacts(matchingName: query)
        let contacts = try store.unifiedContacts(matching: predicate, keysToFetch: keysToFetch)
        return contacts.map { convert($0, fields: fields) }
    }

    /// Search contacts by email substring or domain.
    ///
    /// Contacts has no built-in email predicate, so this enumerates the full
    /// store and filters client-side. Honors `softTimeoutMs` — on large
    /// stores the enumeration stops with partial results once the wall-clock
    /// deadline fires. A walk that ends without the deadline firing is
    /// audited against an independent store recount, so a silently shortened
    /// scan reports partial instead of a complete-looking miss.
    public static func searchByEmail(
        _ query: String,
        fields: [String]? = nil,
        softTimeoutMs: Int = SoftTimeout.defaultMs
    ) throws -> Outcome<[ContactInfo]> {
        let store = CNContactStore()
        try checkAuthorization(store: store)

        let keysToFetch = keysForFields(fields, forceEmails: true)
        let lowercasedQuery = query.lowercased()
        var results: [ContactInfo] = []
        var visited = 0
        var timedOut = false
        let deadline = Date().addingTimeInterval(
            TimeInterval(SoftTimeout.clamp(softTimeoutMs)) / 1000.0
        )
        let request = CNContactFetchRequest(keysToFetch: keysToFetch)
        try store.enumerateContacts(with: request) { contact, stop in
            if Date() >= deadline {
                timedOut = true
                stop.pointee = true
                return
            }
            visited += 1
            let matches = contact.emailAddresses.contains { labeled in
                (labeled.value as String).lowercased().contains(lowercasedQuery)
            }
            if matches {
                results.append(convert(contact, fields: fields, forceEmails: true))
            }
        }
        return auditedOutcome(results: results, visited: visited, timedOut: timedOut, store: store)
    }

    /// Search contacts by phone number.
    ///
    /// `CNContact.predicateForContacts(matching: CNPhoneNumber)` requires a
    /// near-exact string match, so this enumerates the store and compares
    /// digits-only with a last-10-digit fallback (drops a leading country
    /// code) — the same normalization `ContactIndex` uses for mail/messages
    /// sender resolution. Honors `softTimeoutMs` like `searchByEmail`, and
    /// audits a completed walk against a store recount the same way.
    public static func searchByPhone(
        _ query: String,
        fields: [String]? = nil,
        softTimeoutMs: Int = SoftTimeout.defaultMs
    ) throws -> Outcome<[ContactInfo]> {
        let store = CNContactStore()
        try checkAuthorization(store: store)

        guard !query.filter(\.isNumber).isEmpty else {
            return Outcome(results: [], timedOut: false)
        }
        let keysToFetch = keysForFields(fields, forcePhones: true)
        var results: [ContactInfo] = []
        var visited = 0
        var timedOut = false
        let deadline = Date().addingTimeInterval(
            TimeInterval(SoftTimeout.clamp(softTimeoutMs)) / 1000.0
        )
        let request = CNContactFetchRequest(keysToFetch: keysToFetch)
        try store.enumerateContacts(with: request) { contact, stop in
            if Date() >= deadline {
                timedOut = true
                stop.pointee = true
                return
            }
            visited += 1
            let matches = contact.phoneNumbers.contains { labeled in
                phoneMatches(query: query, candidate: labeled.value.stringValue)
            }
            if matches {
                results.append(convert(contact, fields: fields, forcePhones: true))
            }
        }
        return auditedOutcome(results: results, visited: visited, timedOut: timedOut, store: store)
    }

    /// Digits-only phone comparison with last-10 fallback on both sides,
    /// via `ContactIndex.phoneKeys`. Pure — unit-testable without a store.
    static func phoneMatches(query: String, candidate: String) -> Bool {
        let queryKeys = Set(ContactIndex.phoneKeys(query))
        guard !queryKeys.isEmpty else { return false }
        return !queryKeys.isDisjoint(with: ContactIndex.phoneKeys(candidate))
    }

    // MARK: - Get by identifier

    /// Fetch full contact details by CNContact identifier. Always returns all fields.
    public static func getContact(_ identifier: String) throws -> ContactInfo {
        let store = CNContactStore()
        try checkAuthorization(store: store)

        let keysToFetch = allKeys()
        do {
            let contact = try store.unifiedContact(
                withIdentifier: identifier, keysToFetch: keysToFetch
            )
            return convert(contact, fields: nil, fullDetail: true)
        } catch let error as CNError where error.code == .recordDoesNotExist {
            throw ContactsBridgeError.contactNotFound(identifier)
        } catch {
            throw ContactsBridgeError.fetchFailed(error.localizedDescription)
        }
    }

    // MARK: - Create

    /// Create a new contact. Returns a BridgeActionResult with the new contact's identifier.
    public static func createContact(
        givenName: String,
        familyName: String,
        emails: [String] = [],
        phones: [String] = [],
        organization: String? = nil,
        jobTitle: String? = nil
    ) throws -> BridgeActionResult {
        let store = CNContactStore()
        try checkAuthorization(store: store)

        let contact = CNMutableContact()
        contact.givenName = givenName
        contact.familyName = familyName
        contact.emailAddresses = try ContactValueEdit(replace: emails).applyToEmails([]).values
        contact.phoneNumbers = try ContactValueEdit(replace: phones).applyToPhones([]).values
        if let organization {
            contact.organizationName = organization
        }
        if let jobTitle {
            contact.jobTitle = jobTitle
        }

        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: nil)
        do {
            try store.execute(request)
        } catch {
            throw ContactsBridgeError.saveFailed(error.localizedDescription)
        }
        let fullName = CNContactFormatter.string(from: contact, style: .fullName) ?? "\(givenName) \(familyName)"
        return BridgeActionResult(
            success: true,
            action: "create",
            details: ["id": contact.identifier, "fullName": fullName]
        )
    }

    // MARK: - Update

    /// Update fields on an existing contact by identifier. Only non-nil parameters are changed.
    /// The warnings say when a replace dropped values or an add was already there.
    public static func updateContact(
        identifier: String,
        givenName: String? = nil,
        familyName: String? = nil,
        emails: ContactValueEdit = .init(),
        phones: ContactValueEdit = .init(),
        organization: String? = nil,
        jobTitle: String? = nil
    ) throws -> (result: BridgeActionResult, warnings: [String]) {
        let store = CNContactStore()
        try checkAuthorization(store: store)

        let keysToFetch: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactJobTitleKey as CNKeyDescriptor,
        ]
        let immutable: CNContact
        do {
            immutable = try store.unifiedContact(withIdentifier: identifier, keysToFetch: keysToFetch)
        } catch let error as CNError where error.code == .recordDoesNotExist {
            throw ContactsBridgeError.contactNotFound(identifier)
        } catch {
            throw ContactsBridgeError.fetchFailed(error.localizedDescription)
        }

        let contact = immutable.mutableCopy() as! CNMutableContact
        if let givenName { contact.givenName = givenName }
        if let familyName { contact.familyName = familyName }
        var warnings: [String] = []
        if !emails.isEmpty {
            let edited = try emails.applyToEmails(contact.emailAddresses)
            contact.emailAddresses = edited.values
            warnings += edited.warnings
        }
        if !phones.isEmpty {
            let edited = try phones.applyToPhones(contact.phoneNumbers)
            contact.phoneNumbers = edited.values
            warnings += edited.warnings
        }
        if let organization { contact.organizationName = organization }
        if let jobTitle { contact.jobTitle = jobTitle }

        let request = CNSaveRequest()
        request.update(contact)
        do {
            try store.execute(request)
        } catch {
            throw ContactsBridgeError.saveFailed(error.localizedDescription)
        }
        let fullName = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
        let result = BridgeActionResult(
            success: true,
            action: "update",
            details: ["id": identifier, "fullName": fullName]
        )
        return (result, warnings)
    }

    // MARK: - Delete

    /// Delete a contact by identifier.
    public static func deleteContact(identifier: String) throws -> BridgeActionResult {
        let store = CNContactStore()
        try checkAuthorization(store: store)

        let keysToFetch: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            // .fullName descriptor includes givenName and familyName automatically
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        ]
        let immutable: CNContact
        do {
            immutable = try store.unifiedContact(withIdentifier: identifier, keysToFetch: keysToFetch)
        } catch let error as CNError where error.code == .recordDoesNotExist {
            throw ContactsBridgeError.contactNotFound(identifier)
        } catch {
            throw ContactsBridgeError.fetchFailed(error.localizedDescription)
        }

        let fullName = CNContactFormatter.string(from: immutable, style: .fullName) ?? ""
        let contact = immutable.mutableCopy() as! CNMutableContact
        let request = CNSaveRequest()
        request.delete(contact)
        do {
            try store.execute(request)
        } catch {
            throw ContactsBridgeError.deleteFailed(error.localizedDescription)
        }
        return BridgeActionResult(
            success: true,
            action: "delete",
            details: ["id": identifier, "fullName": fullName]
        )
    }

    // MARK: - Groups

    /// List all contact groups with contact counts.
    public static func listGroups() throws -> [ContactGroup] {
        let store = CNContactStore()
        try checkAuthorization(store: store)

        let groups = try store.groups(matching: nil)
        return try groups.map { group in
            let predicate = CNContact.predicateForContactsInGroup(
                withIdentifier: group.identifier
            )
            let contacts = try store.unifiedContacts(
                matching: predicate,
                keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]
            )
            return ContactGroup(
                id: group.identifier,
                name: group.name,
                contactCount: contacts.count
            )
        }
    }

    // MARK: - Private helpers

    private static func checkAuthorization(store: CNContactStore) throws {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized:
            break
        case .notDetermined:
            // Only fall through to the framework's own first-use prompt when a
            // user can actually answer it. In non-interactive contexts (MCP
            // server, headless test runner) the contactsd XPC connection can
            // block indefinitely instead of failing — fail fast like
            // Calendar/Reminders ensureAccess (pippin-0vr pattern).
            guard PermissionPriming.canRequestAccess() else {
                throw ContactsBridgeError.accessDenied
            }
        case .denied, .restricted:
            throw ContactsBridgeError.accessDenied
        @unknown default:
            break
        }
        _ = store // suppress unused warning; store is the caller's instance
    }

    /// Keys needed for minimal field set (id, fullName, primary email, primary phone).
    private static func minimalKeys() -> [CNKeyDescriptor] {
        [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
        ]
    }

    /// All keys for full detail fetch.
    private static func allKeys() -> [CNKeyDescriptor] {
        [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactJobTitleKey as CNKeyDescriptor,
            CNContactBirthdayKey as CNKeyDescriptor,
            CNContactPostalAddressesKey as CNKeyDescriptor,
            CNContactSocialProfilesKey as CNKeyDescriptor,
        ]
    }

    /// Map caller-supplied field names to the appropriate CNKeyDescriptors.
    /// Falls back to minimal keys when `fields` is nil.
    private static func keysForFields(
        _ fields: [String]?,
        forceEmails: Bool = false,
        forcePhones: Bool = false
    ) -> [CNKeyDescriptor] {
        guard let fields else {
            // Minimal already includes emails + phones, covering the
            // force flags used by the email/phone search paths.
            return minimalKeys()
        }

        var keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        ]
        let lowered = fields.map { $0.lowercased() }
        if lowered.contains("emails") || lowered.contains("email") || forceEmails {
            keys.append(CNContactEmailAddressesKey as CNKeyDescriptor)
        }
        if lowered.contains("phones") || lowered.contains("phone") || forcePhones {
            keys.append(CNContactPhoneNumbersKey as CNKeyDescriptor)
        }
        if lowered.contains("organization") {
            keys.append(CNContactOrganizationNameKey as CNKeyDescriptor)
        }
        if lowered.contains("jobtitle") || lowered.contains("job_title") {
            keys.append(CNContactJobTitleKey as CNKeyDescriptor)
        }
        if lowered.contains("birthday") {
            keys.append(CNContactBirthdayKey as CNKeyDescriptor)
        }
        if lowered.contains("postaladdresses") || lowered.contains("postal_addresses") || lowered.contains("address") {
            keys.append(CNContactPostalAddressesKey as CNKeyDescriptor)
        }
        if lowered.contains("socialprofiles") || lowered.contains("social_profiles") || lowered.contains("social") {
            keys.append(CNContactSocialProfilesKey as CNKeyDescriptor)
        }
        return keys
    }

    /// Convert a CNContact to ContactInfo.
    /// - `fields`: nil means minimal (id, fullName, primary email/phone).
    /// - `fullDetail`: true means all fields (used by getContact).
    private static func convert(
        _ contact: CNContact,
        fields: [String]?,
        fullDetail: Bool = false,
        forceEmails: Bool = false,
        forcePhones: Bool = false
    ) -> ContactInfo {
        let fullName = CNContactFormatter.string(from: contact, style: .fullName) ?? ""

        // Determine which fields to populate
        let lowered = fields?.map { $0.lowercased() }
        let hasExplicitFields = lowered != nil

        func include(_ name: String) -> Bool {
            fullDetail || (hasExplicitFields && (lowered!.contains(name))) || false
        }

        let emails: [LabeledValue]
        // `forceEmails`: on the email-search path the matched address must
        // always be shown, even when explicit --fields omit "emails".
        if fullDetail || forceEmails || include("emails") || include("email") {
            emails = contact.emailAddresses.map { labeled in
                LabeledValue(
                    label: cleanLabel(labeled.label),
                    value: labeled.value as String
                )
            }
        } else if fields == nil {
            // Minimal: primary email only
            if let first = contact.emailAddresses.first {
                emails = [LabeledValue(label: cleanLabel(first.label), value: first.value as String)]
            } else {
                emails = []
            }
        } else {
            emails = []
        }

        let phones: [LabeledValue]
        // `forcePhones`: on the phone-search path the matched number must
        // always be shown, even when explicit --fields omit "phones".
        if fullDetail || forcePhones || include("phones") || include("phone") {
            phones = contact.phoneNumbers.map { labeled in
                LabeledValue(
                    label: cleanLabel(labeled.label),
                    value: labeled.value.stringValue
                )
            }
        } else if fields == nil {
            // Minimal: primary phone only
            if let first = contact.phoneNumbers.first {
                phones = [LabeledValue(label: cleanLabel(first.label), value: first.value.stringValue)]
            } else {
                phones = []
            }
        } else {
            phones = []
        }

        let organization: String?
        if fullDetail || include("organization") {
            let org = contact.organizationName
            organization = org.isEmpty ? nil : org
        } else {
            organization = nil
        }

        let jobTitle: String?
        if fullDetail || include("jobtitle") || include("job_title") {
            let title = contact.jobTitle
            jobTitle = title.isEmpty ? nil : title
        } else {
            jobTitle = nil
        }

        let birthday: String?
        if fullDetail || include("birthday") {
            birthday = formatBirthday(contact.birthday)
        } else {
            birthday = nil
        }

        let postalAddresses: [PostalAddress]
        if fullDetail || include("postaladdresses") || include("postal_addresses") || include("address") {
            postalAddresses = contact.postalAddresses.map { labeled in
                let addr = labeled.value
                return PostalAddress(
                    label: cleanLabel(labeled.label),
                    street: addr.street,
                    city: addr.city,
                    state: addr.state,
                    postalCode: addr.postalCode,
                    country: addr.country
                )
            }
        } else {
            postalAddresses = []
        }

        let socialProfiles: [SocialProfile]
        if fullDetail || include("socialprofiles") || include("social_profiles") || include("social") {
            socialProfiles = contact.socialProfiles.map { labeled in
                let profile = labeled.value
                return SocialProfile(
                    service: profile.service,
                    username: profile.username,
                    urlString: profile.urlString.isEmpty ? nil : profile.urlString
                )
            }
        } else {
            socialProfiles = []
        }

        return ContactInfo(
            id: contact.identifier,
            fullName: fullName,
            givenName: contact.givenName,
            familyName: contact.familyName,
            emails: emails,
            phones: phones,
            organization: organization,
            jobTitle: jobTitle,
            birthday: birthday,
            postalAddresses: postalAddresses,
            socialProfiles: socialProfiles
        )
    }

    /// Clean a CNLabeledValue label string to a human-readable form.
    private static func cleanLabel(_ label: String?) -> String? {
        guard let label, !label.isEmpty else { return nil }
        return CNLabeledValue<NSString>.localizedString(forLabel: label)
    }

    /// Format DateComponents birthday.
    private static func formatBirthday(_ components: DateComponents?) -> String? {
        guard let components, let month = components.month, let day = components.day else {
            return nil
        }
        let mm = String(format: "%02d", month)
        let dd = String(format: "%02d", day)
        if let year = components.year, year > 0 {
            return "\(year)-\(mm)-\(dd)"
        } else {
            return "--\(mm)-\(dd)"
        }
    }
}
