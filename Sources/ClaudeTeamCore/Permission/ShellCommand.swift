import Foundation

/// Tách lệnh Bash thành các lệnh con (theo `;`, `&&`, `||`, `|`, `&`, xuống dòng), tôn trọng nháy đơn/kép.
/// Heredoc (`<<'EOF'` … `EOF`) là dữ liệu stdin, không phải lệnh: bỏ qua thân; delimiter không có nháy thì thân
/// còn được shell khai triển nên có `$(`/backtick là phải hỏi. Here-string `<<<` coi như đọc vào.
/// Trả nil (luôn phải hỏi) khi lệnh có thứ không kiểm được: `$(…)`, backtick, `<(…)`, ngoặc `( )`,
/// hoặc ghi ra file (`>`/`>>` tới đâu đó khác `/dev/null`; `2>&1` thì được).
public enum ShellCommand {
    /// Mỗi phần tử là các từ của một lệnh con (đã bỏ nháy, bỏ phép gán `X=y` ở đầu, bỏ redirect).
    public static func split(_ command: String) -> [[String]]? {
        var segments: [[String]] = []
        var words: [String] = []
        var word = ""
        var inWord = false
        var single = false, double = false
        /// Heredocs opened on the current line: (delimiter, quoted, strip leading tabs).
        var heredocs: [(String, Bool, Bool)] = []
        let chars = Array(command)
        var i = 0

        func endWord() {
            if inWord { words.append(word) }
            word = ""; inWord = false
        }
        func endSegment() {
            endWord()
            while let first = words.first, isAssignment(first) { words.removeFirst() }
            if !words.isEmpty { segments.append(words) }
            words = []
        }

        while i < chars.count {
            let c = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            if single {
                if c == "'" { single = false } else { word.append(c) }
                i += 1; continue
            }
            if double {
                if c == "`" || (c == "$" && next == "(") { return nil }
                if c == "\\", let n = next { word.append(n); i += 2; continue }
                if c == "\"" { double = false } else { word.append(c) }
                i += 1; continue
            }
            switch c {
            case "'":
                single = true; inWord = true
            case "\"":
                double = true; inWord = true
            case "\\":
                if let n = next {
                    if n == "\n" { i += 2; continue }  // nối dòng
                    word.append(n); inWord = true; i += 2; continue
                }
            case "`", "(", ")":
                return nil
            case "$" where next == "(":
                return nil
            case " ", "\t":
                endWord()
            case "\n" where !heredocs.isEmpty:
                endSegment()
                // Skip each heredoc body, line by line, up to its delimiter line.
                var j = i + 1
                for (delim, quoted, dash) in heredocs {
                    while j < chars.count {
                        var end = j
                        while end < chars.count && chars[end] != "\n" { end += 1 }
                        var line = String(chars[j..<end])
                        if dash { line = String(line.drop(while: { $0 == "\t" })) }
                        j = end + 1
                        if line == delim { break }
                        if !quoted && (line.contains("$(") || line.contains("`")) { return nil }
                    }
                }
                heredocs = []
                i = j; continue
            case ";", "\n", "|":
                endSegment()
            case "&":
                if next == ">" {
                    // &>file
                    guard let j = redirectTarget(chars, from: i + 2) else { return nil }
                    endWord(); i = j; continue
                }
                endSegment()
            case ">", "<":
                if c == "<" && next == "(" { return nil }
                if c == "<" && next == "<" {
                    var j = i + 2
                    if j < chars.count && chars[j] == "<" {
                        // Here-string: the word after is input.
                        if inWord && !word.isEmpty && word.allSatisfy(\.isNumber) { word = ""; inWord = false }
                        endWord()
                        guard let k = skipWord(chars, from: j + 1) ?? quotedWord(chars, from: j + 1) else { return nil }
                        i = k; continue
                    }
                    let dash = j < chars.count && chars[j] == "-"
                    if dash { j += 1 }
                    while j < chars.count && (chars[j] == " " || chars[j] == "\t") { j += 1 }
                    var delim = ""
                    var quoted = false
                    if j < chars.count && (chars[j] == "'" || chars[j] == "\"") {
                        let q = chars[j]
                        quoted = true
                        j += 1
                        while j < chars.count && chars[j] != q { delim.append(chars[j]); j += 1 }
                        guard j < chars.count else { return nil }
                        j += 1
                    } else {
                        while j < chars.count, !" \t;|&\n<>()'\"`$".contains(chars[j]) {
                            if chars[j] == "\\" { quoted = true } else { delim.append(chars[j]) }
                            j += 1
                        }
                    }
                    guard !delim.isEmpty else { return nil }
                    endWord()
                    heredocs.append((delim, quoted, dash))
                    i = j; continue
                }
                if c == ">" && next == "(" { return nil }
                // Số fd ngay trước (2>) thuộc redirect, không phải một từ.
                if inWord && !word.isEmpty && word.allSatisfy(\.isNumber) { word = ""; inWord = false }
                endWord()
                var j = i + 1
                if c == ">" && j < chars.count && (chars[j] == ">" || chars[j] == "|") { j += 1 }
                if c == ">" && j < chars.count && chars[j] == "&" {
                    // >&2, 2>&1
                    j += 1
                    while j < chars.count && chars[j].isNumber { j += 1 }
                    i = j; continue
                }
                if c == "<" {
                    // Đọc từ file: chỉ đọc, bỏ qua tên file.
                    guard let k = skipWord(chars, from: j) else { return nil }
                    i = k; continue
                }
                guard let k = redirectTarget(chars, from: j) else { return nil }
                i = k; continue
            default:
                word.append(c); inWord = true
            }
            i += 1
        }
        if single || double { return nil }
        endSegment()
        return segments
    }

    /// Lệnh con chỉ đọc, cho qua không cần hỏi.
    public static func isReadOnly(_ words: [String]) -> Bool {
        guard let cmd = words.first else { return true }
        let args = words.dropFirst()
        switch cmd {
        case "cd", "pwd", "ls", "cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "rg", "which", "echo", "printf",
             "file", "stat", "du", "df", "basename", "dirname", "realpath", "readlink", "uniq", "cut", "tr", "diff",
             "jq", "whoami", "date", "uname", "true", "nl", "column", "type":
            return true
        case "sort":
            return !args.contains { $0.hasPrefix("-o") || $0.hasPrefix("--output") }
        case "git":
            // Bỏ các cờ chung (-C dir, --no-pager…) để tìm lệnh con.
            var rest = Array(args)
            while let a = rest.first, a.hasPrefix("-") {
                rest.removeFirst()
                if a == "-C" || a == "-c", !rest.isEmpty { rest.removeFirst() }
            }
            guard let sub = rest.first else { return false }
            return ["status", "log", "diff", "show", "rev-parse", "ls-files", "blame", "grep", "shortlog", "describe"]
                .contains(sub)
        default:
            return false
        }
    }

    private static func isAssignment(_ w: String) -> Bool {
        guard let eq = w.firstIndex(of: "="), eq != w.startIndex else { return false }
        let name = w[..<eq]
        return name.allSatisfy { $0 == "_" || $0.isLetter || $0.isNumber } && !(name.first?.isNumber ?? true)
    }

    /// Đọc tên file sau `>`; chỉ chấp nhận `/dev/null`. Trả vị trí sau tên file.
    private static func redirectTarget(_ chars: [Character], from start: Int) -> Int? {
        var j = start
        while j < chars.count && (chars[j] == " " || chars[j] == "\t") { j += 1 }
        let target = "/dev/null"
        let end = j + target.count
        guard end <= chars.count, String(chars[j..<end]) == target else { return nil }
        if end < chars.count, !" \t;|&\n".contains(chars[end]) { return nil }
        return end
    }

    /// Một từ trong nháy đơn hoặc kép sau `<<<` (kép thì không được có `$(`/backtick). Trả vị trí sau nháy đóng.
    private static func quotedWord(_ chars: [Character], from start: Int) -> Int? {
        var j = start
        while j < chars.count && (chars[j] == " " || chars[j] == "\t") { j += 1 }
        guard j < chars.count, chars[j] == "'" || chars[j] == "\"" else { return nil }
        let q = chars[j]
        j += 1
        let begin = j
        while j < chars.count && chars[j] != q { j += 1 }
        guard j < chars.count else { return nil }
        if q == "\"" {
            let body = String(chars[begin..<j])
            if body.contains("$(") || body.contains("`") { return nil }
        }
        return j + 1
    }

    /// Bỏ qua một từ (tên file sau `<`), không cho nháy hay ký tự đặc biệt.
    private static func skipWord(_ chars: [Character], from start: Int) -> Int? {
        var j = start
        while j < chars.count && (chars[j] == " " || chars[j] == "\t") { j += 1 }
        let begin = j
        while j < chars.count, !" \t;|&\n<>()'\"`$".contains(chars[j]) { j += 1 }
        return j > begin ? j : nil
    }
}
