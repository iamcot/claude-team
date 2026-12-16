import Foundation

/// The team's labels for classifying incidents (KPI tracking), from Settings, one field per line:
/// `zeros-src: sbpa, sct-submit, rule, formgen, sync, ui, user, other`. A Jira label is `<field>-<value>`.
public struct IncidentScheme: Equatable, Sendable {
    public struct Field: Equatable, Sendable {
        public var name: String
        public var values: [String]
    }

    public var fields: [Field]

    /// ZeroS labels (user's strategy doc, 2026-12-16, section 4.4).
    public static let defaultText = """
    zeros-src: sbpa, sct-submit, rule, formgen, sync, ui, user, other
    zeros-silent: s0, s1, s2, s3, s4, none
    zeros-det: customer, internal-alert, internal-test
    zeros-cause: code, config, 3rdparty, data, usage
    zeros-left: test, alert, msg, none
    """

    public init(text: String) {
        fields = text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            let values = parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !name.isEmpty, !name.hasPrefix("#"), !values.isEmpty else { return nil }
            return Field(name: name, values: values)
        }
    }

    public var isEmpty: Bool { fields.isEmpty }

    /// For prompts: one line per field.
    public var promptText: String {
        fields.map { "\($0.name): \($0.values.joined(separator: " | "))" }.joined(separator: "\n")
    }

    /// Jira labels for a classification, in scheme order; values not in the scheme are left out.
    public func labels(_ c: [String: String]) -> [String] {
        fields.compactMap { f in c[f.name].flatMap { v in f.values.contains(v) ? "\(f.name)-\(v)" : nil } }
    }

    /// CSV for KPI tracking: one row per incident, one column per field.
    public func csv(_ incidents: [Incident]) -> String {
        let iso = ISO8601DateFormatter()
        func cell(_ s: String?) -> String {
            let t = s ?? ""
            guard t.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return t }
            return "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var rows = [(["jira_key", "title", "status", "created", "solved", "source", "confidence", "root_cause"]
                     + fields.map(\.name) + ["classification_note", "note_path"]).joined(separator: ",")]
        for i in incidents {
            var r = [i.jiraKey, i.title, i.status.rawValue, iso.string(from: i.createdAt), i.data.solvedAt.map(iso.string(from:)),
                     i.data.source, i.data.confidence.map(String.init), i.data.rootCause]
            r += fields.map { i.data.classification[$0.name] }
            r += [i.data.classificationNote, i.data.notePath]
            rows.append(r.map(cell).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }
}
