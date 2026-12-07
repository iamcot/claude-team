import Foundation

/// Hàm POSIX dùng chung cho server và client.
enum SocketIO {
    static let maxLineBytes = 16 * 1024 * 1024

    static func makeAddress(path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { throw AppSocketError("Socket path too long (\(bytes.count) ≥ \(capacity))") }
        withUnsafeMutablePointer(to: &addr.sun_path) { p in
            p.withMemoryRebound(to: CChar.self, capacity: capacity) { dst in
                for (i, b) in bytes.enumerated() { dst[i] = CChar(bitPattern: b) }
                dst[bytes.count] = 0
            }
        }
        return addr
    }

    static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AppSocketError("socket() failed: \(String(cString: strerror(errno)))") }
        #if canImport(Darwin)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        return fd
    }

    static func setTimeouts(fd: Int32, seconds: Double) {
        guard seconds > 0 else { return }
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Đọc đến hết dòng đầu tiên (không gồm `\n`). nil nếu kết nối đóng trước khi có dữ liệu.
    static func readLine(fd: Int32) throws -> Data? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { throw AppSocketError("timeout") }
                throw AppSocketError("read() failed: \(String(cString: strerror(errno)))")
            }
            if n == 0 { return data.isEmpty ? nil : data }
            if let nl = buf[0..<n].firstIndex(of: 0x0A) {
                data.append(contentsOf: buf[0..<nl])
                return data
            }
            data.append(contentsOf: buf[0..<n])
            if data.count > maxLineBytes { throw AppSocketError("Line too long") }
        }
    }

    static func writeAll(fd: Int32, data: Data) throws {
        var sent = 0
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while sent < data.count {
                let n = write(fd, base + sent, data.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw AppSocketError("write() failed: \(String(cString: strerror(errno)))")
                }
                sent += n
            }
        }
    }
}
