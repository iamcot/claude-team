import Foundation

/// The team's labels for classifying incidents (KPI tracking), from Settings, one field per line:
/// `incident-src: app, api, partner, workflow, sync, user, other`. A Jira label is `<field>-<value>`.
public struct IncidentScheme: Equatable, Sendable {
    public struct Field: Equatable, Sendable {
        /// Jira label prefix, e.g. incident-src.
        public var name: String
        /// Plain title shown in the app, e.g. "Where it broke"; nil = the name.
        public var title: String?
        public var values: [String]
        /// value → plain meaning, e.g. s3 → "User was told it worked".
        public var meanings: [String: String] = [:]

        public var displayTitle: String { title ?? name }
        public func meaning(_ v: String) -> String? { meanings[v] }
    }

    public var fields: [Field]

    /// Labels to start from. A team puts its own in Settings ▸ General ▸ Incident labels.
    public static let defaultText = """
    incident-src (Where it broke): app = App screen, api = Our service, partner = Sending data to a partner system, workflow = Workflow or tasks, sync = Sync job, user = User mistake, other = Something else
    incident-silent (How hidden it was): s0 = No error logged at all, s1 = Error only in our logs, s2 = User saw an unclear error, s3 = User was told it worked, s4 = Wrong data and no error, none = Not hidden
    incident-det (Who found it first): customer = The customer, internal-alert = Our alert, internal-test = Our test
    incident-cause (Type of cause): code = Our code, config = Config or toggle, 3rdparty = Another team's system, data = Bad data, usage = How it was used
    incident-left (What we left behind): test = A test, alert = An alert, msg = A clearer error message, none = Nothing yet
    """

    /// Line: `name (Title): value = meaning, value = meaning` (title and meanings optional).
    public init(text: String) {
        fields = text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            var head = parts[0].trimmingCharacters(in: .whitespaces)
            guard !head.isEmpty, !head.hasPrefix("#") else { return nil }
            var title: String?
            if let open = head.firstIndex(of: "("), head.hasSuffix(")") {
                title = String(head[head.index(after: open)..<head.index(before: head.endIndex)]).trimmingCharacters(in: .whitespaces)
                head = head[..<open].trimmingCharacters(in: .whitespaces)
            }
            var values: [String] = []
            var meanings: [String: String] = [:]
            for item in parts[1].split(separator: ",") {
                let kv = item.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard let v = kv.first, !v.isEmpty else { continue }
                values.append(v)
                if kv.count == 2, !kv[1].isEmpty { meanings[v] = kv[1] }
            }
            guard !head.isEmpty, !values.isEmpty else { return nil }
            return Field(name: head, title: title?.isEmpty == true ? nil : title, values: values, meanings: meanings)
        }
    }

    public var isEmpty: Bool { fields.isEmpty }

    /// For prompts: one line per field.
    public var promptText: String {
        fields.map { f in
            "\(f.name) (\(f.displayTitle)): " + f.values.map { v in f.meaning(v).map { "\(v) = \($0)" } ?? v }.joined(separator: " | ")
        }.joined(separator: "\n")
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
