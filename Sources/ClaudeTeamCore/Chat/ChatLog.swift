import Foundation

/// Dựng danh sách `ChatItem` từ event stream-json (và từ transcript khi mở lại).
/// Thuần dữ liệu, không thread-safe: chủ sở hữu gọi trên một luồng.
public struct ChatLog: Sendable {
    public private(set) var items: [ChatItem] = []

    private var currentAssistant: Int?
    /// Đã nhận text_delta cho message assistant hiện tại → bỏ text trong event `assistant` (đã có).
    private var streamedSinceMessage = false
    /// Message assistant trước đã xong → text kế tiếp cách một dòng trống.
    private var needsSeparator = false
    private var toolRefs: [String: ToolRef] = [:]

    private struct ToolRef: Sendable { var item: Int; var call: Int }

    public init() {}

    /// Dựng từ transcript (mở lại app).
    public init(history: [TranscriptEntry]) {
        for e in history {
            switch e.role {
            case .user:
                let (text, files) = Attachments.split(RoleBlock.display(e.text))
                if !text.isEmpty || !files.isEmpty {
                    items.append(ChatItem(kind: .user, text: text, time: e.timestamp ?? Date(), attachments: files))
                }
            case .assistant:
                let calls = e.toolUses.enumerated().map { i, t in
                    ToolCallItem(id: t.id ?? "h\(items.count)-\(i)", name: t.name,
                                 summary: ToolSummary.summarize(name: t.name, input: JSONValue.parse(t.inputJSON) ?? .object([:])),
                                 status: .done)
                }
                items.append(ChatItem(kind: .assistant, text: e.text, toolCalls: calls, time: e.timestamp ?? Date()))
            case .threadReport:
                items.append(ChatItem(kind: .threadReport, text: e.text, time: e.timestamp ?? Date(), attributes: e.attributes))
            case .handoff:
                items.append(ChatItem(kind: .handoff, text: e.text, time: e.timestamp ?? Date()))
            }
        }
    }

    public mutating func appendUser(_ text: String, time: Date = Date()) {
        finishTurn()
        let (body, files) = Attachments.split(text)
        items.append(ChatItem(kind: .user, text: body, time: time, attachments: files))
    }

    /// A thread report card. It does not end the assistant turn in progress: the report reaches claude only after
    /// that turn (batched), so the streaming message above the card keeps growing instead of being cut in two.
    public mutating func appendReport(body: String, attributes: [String: String], time: Date = Date()) {
        items.append(ChatItem(kind: .threadReport, text: body, time: time, attributes: attributes))
    }

    public mutating func appendHandoff(_ text: String, time: Date = Date()) {
        finishTurn()
        items.append(ChatItem(kind: .handoff, text: text, time: time))
    }

    public mutating func appendNotice(_ kind: ChatItem.Kind, _ text: String) {
        items.append(ChatItem(kind: kind, text: text))
    }

    public mutating func addPermission(_ ask: PermissionAsk) {
        guard !items.contains(where: { $0.permission?.id == ask.id }) else { return }
        items.append(ChatItem(kind: .permission, time: ask.askedAt, permission: ask))
    }

    public mutating func resolvePermission(id: String, outcome: PermissionOutcome) {
        guard let i = items.lastIndex(where: { $0.permission?.id == id }) else { return }
        items[i].permissionOutcome = outcome
    }

    /// Lượt đang chạy bị ngắt hoặc process chết: tắt trạng thái streaming.
    public mutating func finishTurn() {
        if let i = currentAssistant, i < items.count {
            items[i].streaming = false
            for c in items[i].toolCalls.indices where items[i].toolCalls[c].status == .running {
                items[i].toolCalls[c].status = .done
            }
        }
        currentAssistant = nil
        streamedSinceMessage = false
        needsSeparator = false
    }

    public mutating func apply(_ ev: StreamEvent) {
        switch ev {
        case .streamDelta(let text, let parent):
            guard parent == nil, !text.isEmpty else { return }
            let i = ensureAssistant()
            appendText(text, to: i)
            streamedSinceMessage = true

        case .assistant(let m):
            guard m.parentToolUseId == nil else { return }
            var i = ensureAssistant()
            for block in m.content {
                switch block {
                case .text(let t):
                    if !streamedSinceMessage && !t.isEmpty { appendText(t, to: i); i = currentAssistant ?? i }
                case .toolUse(let id, let name, let input):
                    // The same tool_use id can arrive twice (repeated assistant event); a duplicate id in the UI
                    // list makes SwiftUI's stack layout corrupt its children and crash.
                    if toolRefs[id] != nil { continue }
                    let call = ToolCallItem(id: id, name: name, summary: ToolSummary.summarize(name: name, input: input))
                    toolRefs[id] = ToolRef(item: i, call: items[i].toolCalls.count)
                    items[i].toolCalls.append(call)
                default:
                    break
                }
            }
            streamedSinceMessage = false
            needsSeparator = false

        case .user(let m):
            for block in m.content {
                if case .toolResult(let id, _, let isError) = block, let ref = toolRefs[id],
                   ref.item < items.count, ref.call < items[ref.item].toolCalls.count {
                    items[ref.item].toolCalls[ref.call].status = isError ? .error : .done
                }
            }

        case .result(let r):
            finishTurn()
            if !r.isSuccess {
                let detail = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if r.subtype == "error_during_execution" && detail.isEmpty {
                    items.append(ChatItem(kind: .info, text: "Turn stopped."))
                } else if r.subtype == "error_max_turns" {
                    items.append(ChatItem(kind: .info, text: "Stopped: this took too many steps. Send “continue” to go on, or ask something narrower."))
                } else {
                    items.append(ChatItem(kind: .error, text: detail.isEmpty ? "Turn ended with an error: \(r.subtype)" : detail))
                }
            }

        default:
            break
        }
    }

    private mutating func ensureAssistant() -> Int {
        if let i = currentAssistant, i < items.count { return i }
        items.append(ChatItem(kind: .assistant, streaming: true))
        currentAssistant = items.count - 1
        streamedSinceMessage = false
        needsSeparator = false
        return items.count - 1
    }

    /// Text that comes after tool calls starts a new message, so a message reads "text, then its tools" and the
    /// tools of earlier steps stay above the text that followed them instead of piling up in one block.
    private mutating func appendText(_ text: String, to i: Int) {
        var i = i
        if !items[i].toolCalls.isEmpty {
            items[i].streaming = false
            items.append(ChatItem(kind: .assistant, streaming: true))
            i = items.count - 1
            currentAssistant = i
            needsSeparator = false
        }
        if needsSeparator && !items[i].text.isEmpty { items[i].text += "\n\n" }
        needsSeparator = false
        items[i].text += text
    }
}
