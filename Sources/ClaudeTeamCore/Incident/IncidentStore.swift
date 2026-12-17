import Foundation

/// Table `incidents`: one row per investigation, the findings as one JSON document (`data_json`).
/// It holds what the threads recorded through the incident tools, not chat content.
public final class IncidentStore {
    private let db: Database
    public init(db: Database) { self.db = db }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    static func encode(_ d: IncidentData) -> String {
        (try? encoder.encode(d)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func decode(_ s: String?) -> IncidentData {
        guard let s, let data = s.data(using: .utf8) else { return IncidentData() }
        return (try? JSONDecoder().decode(IncidentData.self, from: data)) ?? IncidentData()
    }

    private func incidentFrom(_ r: Row) -> Incident? {
        guard let id = r.string("id"), let pid = r.string("project_id"), let title = r.string("title"),
              let status = r.string("status").flatMap(IncidentStatus.init(rawValue:)),
              let c = r.date("created_at"), let u = r.date("updated_at") else { return nil }
        return Incident(id: id, projectId: pid, jiraKey: r.string("jira_key"), title: title, status: status,
                        hidden: (r.int("hidden") ?? 0) != 0, data: Self.decode(r.string("data_json")),
                        createdAt: c, updatedAt: u)
    }

    public func insert(_ i: Incident) throws {
        try db.execute("""
            INSERT INTO incidents (id, project_id, jira_key, title, status, hidden, data_json, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(i.id), .text(i.projectId), .optText(i.jiraKey), .text(i.title), .text(i.status.rawValue),
                  .int(i.hidden ? 1 : 0), .text(Self.encode(i.data)), .optDate(i.createdAt), .optDate(i.updatedAt)])
    }

    /// Writes every field of the incident (the row must exist).
    public func save(_ i: Incident) throws {
        try db.execute("""
            UPDATE incidents SET jira_key = ?, title = ?, status = ?, hidden = ?, data_json = ?, updated_at = ?
            WHERE id = ?
            """, [.optText(i.jiraKey), .text(i.title), .text(i.status.rawValue), .int(i.hidden ? 1 : 0),
                  .text(Self.encode(i.data)), .optDate(i.updatedAt), .text(i.id)])
    }

    public func get(id: String) throws -> Incident? {
        try db.query("SELECT * FROM incidents WHERE id = ?", [.text(id)]).first.flatMap(incidentFrom)
    }

    /// Newest first; hidden ones too (the app filters).
    public func list(projectId: String) throws -> [Incident] {
        try db.query("SELECT * FROM incidents WHERE project_id = ? ORDER BY created_at DESC, id",
                     [.text(projectId)]).compactMap(incidentFrom)
    }

    /// Every project's incidents (incidents are shown app-wide), newest first; hidden ones too.
    public func listAll() throws -> [Incident] {
        try db.query("SELECT * FROM incidents ORDER BY created_at DESC, id").compactMap(incidentFrom)
    }

    /// Latest incident of this Jira key in the project, hidden or not.
    public func latest(projectId: String, jiraKey: String) throws -> Incident? {
        try db.query("""
            SELECT * FROM incidents WHERE project_id = ? AND jira_key = ? COLLATE NOCASE
            ORDER BY created_at DESC LIMIT 1
            """, [.text(projectId), .text(jiraKey)]).first.flatMap(incidentFrom)
    }

    public func delete(id: String) throws {
        try db.execute("DELETE FROM incidents WHERE id = ?", [.text(id)])
    }
}
