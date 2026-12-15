import Contacts
import Foundation

/// How one `contacts edit` changes a contact's phones or emails. Each entry is
/// `VALUE` or `LABEL:VALUE`; `:VALUE` means no label.
public struct ContactValueEdit: Sendable, Equatable {
    /// Replaces every existing value; `["none"]` clears them.
    public var replace: [String] = []
    public var add: [String] = []
    public var remove: [String] = []

    public init(replace: [String] = [], add: [String] = [], remove: [String] = []) {
        self.replace = replace
        self.add = add
        self.remove = remove
    }

    var isEmpty: Bool { replace.isEmpty && add.isEmpty && remove.isEmpty }

    private static func clears(_ raw: String) -> Bool { raw.lowercased() == "none" }

    /// What is wrong with the entries given for `--<option>`, or nil.
    func problem(option: String) -> String? {
        if !replace.isEmpty, !add.isEmpty || !remove.isEmpty {
            return "--\(option) replaces every \(option), so it cannot be combined with --add-\(option) or --remove-\(option)."
        }
        if replace.count > 1, replace.contains(where: Self.clears) {
            return "--\(option) none clears every \(option) and takes no other value."
        }
        if (add + remove).contains(where: Self.clears) || (replace + add + remove).contains(where: { Entry($0).value.isEmpty }) {
            return "Each \(option) must be a value or LABEL:VALUE. To clear them all, pass --\(option) none."
        }
        return nil
    }

    struct Entry {
        /// Nil when the caller named no label; an empty string asks for none.
        let label: String?
        let value: String

        init(_ raw: String) {
            // The last colon: a custom label may hold one, a phone or email does not.
            let colon = raw.lastIndex(of: ":")
            label = colon.map { raw[..<$0].trimmingCharacters(in: .whitespaces) }
            value = raw[(colon.map { raw.index(after: $0) } ?? raw.startIndex)...].trimmingCharacters(in: .whitespaces)
        }
    }

    private static let knownLabels = [
        CNLabelHome, CNLabelWork, CNLabelSchool, CNLabelOther, CNLabelEmailiCloud,
        CNLabelPhoneNumberiPhone, CNLabelPhoneNumberAppleWatch, CNLabelPhoneNumberMobile, CNLabelPhoneNumberMain,
        CNLabelPhoneNumberHomeFax, CNLabelPhoneNumberWorkFax, CNLabelPhoneNumberOtherFax, CNLabelPhoneNumberPager,
    ]

    /// The stored label for a typed one: the English name or the name
    /// `contacts show` prints, else a custom label. Empty means none.
    static func storedLabel(_ typed: String) -> String? {
        guard !typed.isEmpty else { return nil }
        return knownLabels.first { known in
            let english = known.replacingOccurrences(of: "_$!<", with: "").replacingOccurrences(of: ">!$_", with: "")
            return [english, CNLabeledValue<NSString>.localizedString(forLabel: known)]
                .contains { $0.caseInsensitiveCompare(typed) == .orderedSame }
        } ?? typed
    }

    /// `existing` after the edit. Values the edit does not name are returned as
    /// they were, label included.
    func apply<Value>(
        to existing: [CNLabeledValue<Value>], kind: String, defaultLabel: String,
        make: (String) -> Value, text: (Value) -> String, matches: (String, String) -> Bool
    ) throws -> (values: [CNLabeledValue<Value>], warnings: [String]) {
        func labeled(_ entry: Entry, fallback: String?) -> CNLabeledValue<Value> {
            CNLabeledValue(label: entry.label.map(Self.storedLabel) ?? fallback, value: make(entry.value))
        }
        if !replace.isEmpty {
            let entries = replace.contains(where: Self.clears) ? [] : replace.map(Entry.init)
            let values = entries.enumerated().map { index, entry in
                labeled(entry, fallback: index < existing.count ? existing[index].label : defaultLabel)
            }
            let dropped = existing.filter { old in !entries.contains { matches($0.value, text(old.value)) } }.count
            let warnings = dropped > 0 && existing.count > 1
                ? ["--\(kind) replaced the whole list: \(dropped) of the contact's \(existing.count) \(kind) entries are gone. Use --add-\(kind) and --remove-\(kind) to change one and keep the rest."]
                : []
            return (values, warnings)
        }
        var values = existing
        var warnings: [String] = []
        for entry in remove.map(Entry.init) {
            let exact = values.filter { text($0.value) == entry.value }
            let found = exact.isEmpty ? values.filter { matches(entry.value, text($0.value)) } : exact
            guard !found.isEmpty else { throw ContactsBridgeError.valueNotFound(kind: kind, value: entry.value) }
            values.removeAll { found.contains($0) }
        }
        for entry in add.map(Entry.init) {
            guard !values.contains(where: { matches(entry.value, text($0.value)) }) else {
                warnings.append("The contact already has the \(kind) \(entry.value), so it was not added again.")
                continue
            }
            values.append(labeled(entry, fallback: defaultLabel))
        }
        return (values, warnings)
    }

    func applyToPhones(_ existing: [CNLabeledValue<CNPhoneNumber>]) throws -> (values: [CNLabeledValue<CNPhoneNumber>], warnings: [String]) {
        try apply(
            to: existing, kind: "phone", defaultLabel: CNLabelPhoneNumberMobile,
            make: CNPhoneNumber.init(stringValue:), text: \.stringValue,
            matches: { $0 == $1 || ContactsBridge.phoneMatches(query: $0, candidate: $1) }
        )
    }

    func applyToEmails(_ existing: [CNLabeledValue<NSString>]) throws -> (values: [CNLabeledValue<NSString>], warnings: [String]) {
        try apply(
            to: existing, kind: "email", defaultLabel: CNLabelWork,
            make: { $0 as NSString }, text: { $0 as String },
            matches: { $0.caseInsensitiveCompare($1) == .orderedSame }
        )
    }
}
