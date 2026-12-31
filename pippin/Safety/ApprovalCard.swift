import Foundation

enum ApprovalCard {
    static let bodyPreviewLength = 700
    static func oneLine(_ text: String, limit: Int = 300) -> String {
        shorten(visible(text).split(whereSeparator: \.isWhitespace).joined(separator: " "), limit: limit)
    }

    /// Keeps newlines; replaces every other invisible character with a mark.
    static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar == "\n" || scalar == "\t": out.append(scalar)
            case .lineSeparator, .paragraphSeparator: out.append("\n")
            case .control, .format, .surrogate, .privateUse, .unassigned: out.append("\u{FFFD}")
            // Letters and symbols that show nothing.
            case _ where [0x034F, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x2800, 0x3164, 0xFFA0].contains(scalar.value): out.append("\u{FFFD}")
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    static func shorten(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = limit * 2 / 3
        let tail = limit - head
        return "\(text.prefix(head)) [... \(text.count - limit) characters not shown ...] \(text.suffix(tail))"
    }

    /// Facts first, then the body quoted line by line, so text written by the
    /// caller cannot pass for something Pippin says.
    static func message(_ request: ActionApprovalRequest) -> String {
        var lines = ["\(oneLine(request.caller.displayName, limit: 120)) wants to \(request.action).", ""]
        let mail = StandingApprovals.mail.contains(request.tool)
        let limit = mail ? Int.max : 24
        lines += request.facts.prefix(limit).map { "\(oneLine($0.label, limit: 40)): \(oneLine($0.value, limit: mail ? Int.max : 300))" }
        if request.facts.count > limit { lines.append("... and \(request.facts.count - 24) more details") }
        if let body = request.body, !body.isEmpty {
            let shown = shorten(visible(body), limit: bodyPreviewLength)
            var quoted = shown.split(separator: "\n", omittingEmptySubsequences: false).map { "|  \($0)" }
            if quoted.count > 14 { quoted = quoted.prefix(12) + ["|  [... \(quoted.count - 12) more lines ...]"] }
            lines += ["", "Text (\(body.count) characters):"] + quoted
        }
        lines += ["", "Allow it only if you asked for exactly this. It is refused if you do nothing."]
        return lines.joined(separator: "\n")
    }

    /// True when `message` had to leave part of the request out.
    static func isShortened(_ request: ActionApprovalRequest) -> Bool {
        let body = request.body ?? ""
        return body.count > bodyPreviewLength || body.split(separator: "\n", omittingEmptySubsequences: false).count > 14
            || request.facts.count > 24 || request.facts.contains { $0.value.count > 300 }
    }

    /// The whole request as plain text, for the "Show Full Text" window.
    static func fullText(_ request: ActionApprovalRequest) -> String {
        (["\(oneLine(request.caller.displayName, limit: 120)) wants to \(request.action).", ""] + details(request)
            + ["", "This is a copy for reading. Answer in your app."]).joined(separator: "\n")
    }

    /// Every fact and all of the body, quoted line by line.
    static func details(_ request: ActionApprovalRequest) -> [String] {
        var lines = request.facts.map { "\(oneLine($0.label, limit: 40)): \(oneLine($0.value, limit: Int.max))" }
        if let body = request.body { lines += ["", "Text (\(body.count) characters):", "", visible(body).components(separatedBy: "\n").map { "|  " + $0 }.joined(separator: "\n")] }
        return lines
    }
}

extension ApprovalCard {
    static func form(_ request: ActionApprovalRequest, directory: String, always: AlwaysAllow.Action?, list: [String]?) throws -> (JSONValue, String?) {
        let local = request.caller.id == "local"
        let first = "\(oneLine(request.caller.displayName)) wants to \(request.action)."
        let full = list.map { ([first] + $0).joined(separator: "\n") } ?? fullText(request)
        var lines = list.map { [first] + $0.prefix(5).map { shorten($0, limit: 180) } } ?? message(request).components(separatedBy: "\n").filter { !$0.isEmpty }
        var path: String?
        if StandingApprovals.mail.contains(request.tool), lines.joined(separator: "\n").count > 20000 {
            throw SafetyError.approvalUnavailable(tool: request.tool, reason: "Split this mail into smaller recipient groups.")
        }
        if !local {
            guard full.count <= 20000 else { throw SafetyError.approvalUnavailable(tool: request.tool, reason: "Split this request into smaller calls.") }
            lines = [full]
        } else if list.map({ $0.count > 3 || $0.contains { $0.count > 180 } }) ?? (lines.count > 3 || isShortened(request)) {
            let fm = FileManager.default
            try fm.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
            for file in try fm.contentsOfDirectory(atPath: directory) where file.hasSuffix(".txt") && UUID(uuidString: String(file.dropLast(4))) != nil {
                let old = directory + "/" + file
                if let date = try fm.attributesOfItem(atPath: old)[.modificationDate] as? Date, date.timeIntervalSinceNow < -3600 {
                    try? fm.removeItem(atPath: old)
                }
            }
            let file = directory + "/" + UUID().uuidString + ".txt"
            try PrivateFile.writeAtomically(Data(full.utf8), to: file)
            path = file
            if let list, list.count > 5 { lines.append("Review all \(list.count) actions in the full list before approving.") }
            lines.insert((list == nil ? "Full text: " : "Full list: ") + file, at: 1)
            Task {
                try? await Task.sleep(for: .seconds(3600))
                try? FileManager.default.removeItem(atPath: file)
            }
        }
        func option(_ value: String, _ title: String) -> JSONValue {
            .object(["const": .string(value), "title": .string(title)])
        }
        var choices = [option("deny", "Deny"), option("allow_once", list.map { "Allow all \($0.count), once" } ?? "Allow once")]
        var help = "Nothing happens unless you pick an allow option."
        if let always {
            choices.append(option("allow_always", "Always allow \(oneLine(request.caller.shortName, limit: 60)) to \(always.phrase)"))
            help += " " + ApprovalWindow.note(always, for: request.caller)
        }
        let decision = JSONValue.object(["type": .string("string"), "title": .string("Decision"), "description": .string(help), "oneOf": .array(choices)])
        return (.object(["mode": .string("form"), "message": .string(lines.joined(separator: "\n")), "requestedSchema": .object([
            "type": .string("object"), "required": .array([.string("decision")]), "properties": .object(["decision": decision]),
        ])]), path)
    }
}
