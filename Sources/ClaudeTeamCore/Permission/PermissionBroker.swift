import Foundation

/// Một yêu cầu quyền đang chờ người dùng (hiện thành thẻ trong đúng thread).
public struct PermissionAsk: Equatable, Sendable, Identifiable {
    public let id: String
    public let threadId: String
    public let toolName: String
    /// Mô tả ngắn: lệnh Bash, đường dẫn file… (không chứa nội dung file).
    public let summary: String
    /// Quy tắc sẽ lưu nếu bấm "Luôn cho phép".
    public let rule: ToolRule
    public let askedAt: Date

    public init(id: String = UUID().uuidString, threadId: String, toolName: String, summary: String,
                rule: ToolRule, askedAt: Date = Date()) {
        self.id = id; self.threadId = threadId; self.toolName = toolName
        self.summary = summary; self.rule = rule; self.askedAt = askedAt
    }
}

public enum PermissionChoice: Sendable, Equatable {
    case allowOnce, allowAlways, deny
}

public enum PermissionOutcome: Sendable, Equatable {
    case allowed, allowedAlways, denied, timedOut, cancelled

    public var label: String {
        switch self {
        case .allowed: return "Đã cho phép"
        case .allowedAlways: return "Đã cho phép luôn"
        case .denied: return "Đã từ chối"
        case .timedOut: return "Hết giờ chờ, đã từ chối"
        case .cancelled: return "Đã huỷ"
        }
    }
}

/// Trả lời `permission_prompt`: kiểm vai trò → quy tắc đã lưu → hỏi người dùng (chờ tới khi bấm hoặc hết giờ).
/// Tin từ thread con không bao giờ được coi là người dùng đồng ý: chỉ `decide` (từ UI) mới cho phép.
public final class PermissionBroker: @unchecked Sendable {
    /// Quy tắc "luôn cho phép" áp cho thread.
    public typealias RuleLookup = @Sendable (_ threadId: String) -> [ToolRule]
    public typealias RuleSaver = @Sendable (_ threadId: String, _ rule: ToolRule) -> Void
    /// Trả lý do từ chối nếu vai trò của thread không được dùng tool này.
    public typealias RolePolicy = @Sendable (_ threadId: String, _ toolName: String) -> String?

    public var onAsk: (@Sendable (PermissionAsk) -> Void)?
    public var onResolved: (@Sendable (_ ask: PermissionAsk, _ outcome: PermissionOutcome) -> Void)?
    public var timeout: TimeInterval

    private let rules: RuleLookup
    private let saveRule: RuleSaver
    private let policy: RolePolicy
    private let lock = NSLock()
    private var waiting: [String: Waiter] = [:]

    private struct Waiter {
        let ask: PermissionAsk
        let continuation: CheckedContinuation<PermissionOutcome, Never>
    }

    public init(timeout: TimeInterval = 540,
                rules: @escaping RuleLookup = { _ in [] },
                saveRule: @escaping RuleSaver = { _, _ in },
                policy: @escaping RolePolicy = { _, _ in nil }) {
        self.timeout = timeout
        self.rules = rules
        self.saveRule = saveRule
        self.policy = policy
    }

    /// Kết quả theo định dạng Claude Code đọc: `{"behavior":"allow","updatedInput":…}` hoặc `{"behavior":"deny","message":…}`.
    public func ask(threadId: String, toolName: String, input: JSONValue) async -> JSONValue {
        if let reason = policy(threadId, toolName) { return Self.deny(reason) }
        if rules(threadId).contains(where: { $0.matches(toolName: toolName, input: input) }) {
            return Self.allow(input)
        }
        let ask = PermissionAsk(threadId: threadId, toolName: toolName,
                                summary: ToolSummary.summarize(name: toolName, input: input),
                                rule: ToolRule.from(toolName: toolName, input: input))
        let outcome: PermissionOutcome = await withCheckedContinuation { cont in
            register(ask, cont)
        }
        onResolved?(ask, outcome)
        switch outcome {
        case .allowed, .allowedAlways:
            return Self.allow(input)
        case .timedOut:
            return Self.deny("Người dùng chưa trả lời yêu cầu quyền. Nói ngắn gọn bạn cần làm gì để họ thử lại.")
        case .cancelled:
            return Self.deny("Lượt đã bị dừng, yêu cầu quyền bị huỷ.")
        case .denied:
            return Self.deny("Người dùng đã từ chối quyền dùng \(toolName). Đừng tìm cách khác để vượt qua; hỏi họ muốn làm thế nào.")
        }
    }

    /// Gọi từ UI (thẻ trong chat).
    public func decide(_ id: String, _ choice: PermissionChoice) {
        guard let w = take(id) else { return }
        switch choice {
        case .allowOnce:
            w.continuation.resume(returning: .allowed)
        case .allowAlways:
            saveRule(w.ask.threadId, w.ask.rule)
            w.continuation.resume(returning: .allowedAlways)
        case .deny:
            w.continuation.resume(returning: .denied)
        }
    }

    /// Huỷ mọi yêu cầu đang chờ của thread (bấm Dừng, process chết).
    public func cancelAll(threadId: String) {
        let ids: [String] = locked { waiting.values.filter { $0.ask.threadId == threadId }.map(\.ask.id) }
        for id in ids { take(id)?.continuation.resume(returning: .cancelled) }
    }

    public var pending: [PermissionAsk] {
        locked { waiting.values.map(\.ask).sorted { $0.askedAt < $1.askedAt } }
    }

    // MARK: - Nội bộ (đồng bộ, không gọi khoá trực tiếp trong hàm async)

    private func register(_ ask: PermissionAsk, _ cont: CheckedContinuation<PermissionOutcome, Never>) {
        locked { waiting[ask.id] = Waiter(ask: ask, continuation: cont) }
        onAsk?(ask)
        let id = ask.id
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.take(id)?.continuation.resume(returning: .timedOut)
        }
    }

    private func take(_ id: String) -> Waiter? {
        locked { waiting.removeValue(forKey: id) }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    public static func allow(_ input: JSONValue) -> JSONValue {
        ["behavior": "allow", "updatedInput": input]
    }

    public static func deny(_ message: String) -> JSONValue {
        ["behavior": "deny", "message": .string(message)]
    }
}
