import Foundation

/// Dòng `[now …]` đầu mỗi tin gửi phiên dài hạn, vì phiên resume nhiều ngày không biết giờ máy.
/// Dạng: `[now 2026-12-07T19:53:00+07:00 Mon Asia/Ho_Chi_Minh]`.
public enum NowStamp {
    public static func make(_ date: Date = Date(), timeZone: TimeZone = .current, hint: String? = nil) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx EEE"
        var s = "[now \(f.string(from: date)) \(timeZone.identifier)"
        if let hint, !hint.isEmpty { s += " app-hint: \(hint)" }
        return s + "]"
    }

    /// Thêm dòng stamp vào đầu tin.
    public static func prefix(_ text: String, date: Date = Date(), timeZone: TimeZone = .current) -> String {
        make(date, timeZone: timeZone) + "\n" + text
    }

    /// Bỏ dòng `[now …]` ở đầu (nếu có) để hiển thị.
    public static func strip(_ text: String) -> String {
        guard text.hasPrefix("[now ") else { return text }
        guard let nl = text.firstIndex(of: "\n") else {
            return text.hasSuffix("]") ? "" : text
        }
        let first = text[..<nl]
        guard first.hasSuffix("]") else { return text }
        return String(text[text.index(after: nl)...])
    }
}
