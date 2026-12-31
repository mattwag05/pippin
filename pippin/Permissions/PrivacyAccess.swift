import Contacts
import EventKit
import Foundation

/// Why Calendar, Reminders or Contacts could not be read, and the one step that
/// fixes it, for the exact file (or app) macOS keeps the answer for. "Never
/// asked" and "turned off" need different steps, so they read differently.
public enum PrivacyAccess: String, Sendable {
    case calendar = "Calendar", reminders = "Reminders", contacts = "Contacts"

    var name: String { rawValue }

    /// Its page under System Settings > Privacy & Security.
    var pane: String { self == .calendar ? "Calendars" : name }

    var state: PermissionState {
        switch self {
        case .calendar: PermissionMapping.state(forEventKit: EKEventStore.authorizationStatus(for: .event))
        case .reminders: PermissionMapping.state(forEventKit: EKEventStore.authorizationStatus(for: .reminder))
        case .contacts: PermissionMapping.state(forContacts: CNContactStore.authorizationStatus(for: .contacts))
        }
    }

    func message(state: PermissionState? = nil, target: FullDiskAccessGuide.Target = FullDiskAccessGuide.current) -> String {
        let who = target.kind == .pippin ? "this copy of Pippin (\(target.path))" : "\(target.name), the app that started Pippin"
        switch state ?? self.state {
        case .notDetermined:
            return "macOS has not asked yet whether \(who) may use \(name). Nothing was refused. \(step(state: .notDetermined, target: target))"
        case .granted:
            return "\(name) could not be read, although macOS lists access as allowed for \(who). Run `pippin doctor`."
        default:
            return "\(name) access is turned off for \(who). \(step(state: .denied, target: target))"
        }
    }

    func step(state: PermissionState? = nil, target: FullDiskAccessGuide.Target = FullDiskAccessGuide.current) -> String {
        let file = target.kind == .pippin ? target.path : ExecutablePath.currentResolved
        if (state ?? self.state) == .notDetermined {
            return "Run `\(Self.quoted(file)) setup \(rawValue.lowercased())` on this Mac, or ask an agent there to set up \(name), and click Allow when macOS asks. Permission belongs to that exact file, so a copy or a new location is asked again."
        }
        return "Turn on \(target.kind == .pippin ? "pippin" : target.name) under System Settings > Privacy & Security > \(pane)\(self == .contacts ? "" : ", with full access"), then try again."
    }

    private static func quoted(_ path: String) -> String {
        path.allSatisfy { $0.isLetter || $0.isNumber || "/._-+".contains($0) } ? path : "'\(path.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
