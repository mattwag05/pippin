import Foundation

/// Shared JSON field-projection used by `--fields` on the agent envelope path.
///
/// Projection keeps only the requested top-level keys. The rules cover every
/// payload shape pippin emits:
/// - **array of objects** → each element projected to `fields`
/// - **object with an `items` array** (a paginated page) → `items` elements
///   projected, sibling keys like `next_cursor` preserved
/// - **plain object** (e.g. a single `show` result) → projected to `fields`
/// - **scalars / non-object elements** → returned unchanged
public enum FieldProjection {
    /// `--fields all`: no projection, including no default trimming.
    public static let all = "all"

    /// Parse a comma-separated `--fields` string into a trimmed, de-blanked
    /// list. Returns `nil` for nil/empty input so callers can treat "no
    /// projection" uniformly.
    public static func parse(_ fields: String?) -> [String]? {
        guard let fields else { return nil }
        let list = fields
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return list.isEmpty ? nil : list
    }

    /// Project an already-deserialized JSON value (the output of
    /// `JSONSerialization.jsonObject`).
    public static func project(_ json: Any, fields: [String]) -> Any {
        if let array = json as? [Any] {
            return array.map { projectElement($0, fields: fields) }
        }
        if let dict = json as? [String: Any] {
            if let key = rowsKey(in: dict), let rows = dict[key] as? [Any] {
                var out = dict
                out[key] = rows.map { projectElement($0, fields: fields) }
                return out
            }
            return projectElement(dict, fields: fields)
        }
        return json
    }

    /// Encode `value`, then project — the entry point most callers want.
    /// Returns a `JSONSerialization`-compatible object ready to re-serialize.
    public static func projectedObject(
        _ value: some Encodable, fields: [String], shortId: (([String: Any]) -> String?)? = nil
    ) throws -> Any {
        let encoder = agentPayloadEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        var json = try JSONSerialization.jsonObject(with: data)
        if let shortId, let rows = json as? [[String: Any]] {
            json = rows.map { row in shortId(row).map { row.merging(["id": $0]) { $1 } } ?? row }
        }
        return project(json, fields: fields)
    }

    /// Requested fields present on no row, so a typo is visible rather than
    /// silently producing empty objects. An empty result names nothing.
    static func fieldsInNoRow(_ value: some Encodable, fields: [String]) throws -> [String] {
        let json = try JSONSerialization.jsonObject(with: agentPayloadEncoder().encode(value))
        let rows: [[String: Any]]
        if let dict = json as? [String: Any] {
            rows = rowsKey(in: dict).flatMap { dict[$0] as? [[String: Any]] } ?? [dict]
        } else {
            rows = (json as? [[String: Any]]) ?? []
        }
        guard !rows.isEmpty else { return [] }
        let present = Set(rows.flatMap(\.keys))
        return fields.filter { !present.contains($0) }
    }

    /// The key holding the rows when a payload wraps them next to metadata
    /// (`items` for pages, `matches` for `messages search`, `messages` for
    /// `messages show`).
    private static func rowsKey(in dict: [String: Any]) -> String? {
        ["items", "matches", "messages"].first { dict[$0] is [Any] }
    }

    private static func projectElement(_ element: Any, fields: [String]) -> Any {
        guard let dict = element as? [String: Any] else { return element }
        return fields.reduce(into: [String: Any]()) { result, field in
            if let value = dict[field] { result[field] = value }
        }
    }
}
