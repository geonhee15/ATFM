import Foundation
import Security

// KDE Connect turns the usual roles around — the device that accepted the TCP connection speaks TLS as the
// client — and starts TLS only after a line of plain text. The system's newer network API can do neither on one
// connection, so this uses the older one (Secure Transport) straight on a socket. The phone app speaks TLS 1.2.

private let phoneTLSRead: SSLReadFunc = { connection, data, length in
    let channel = Unmanaged<PhoneTLS>.fromOpaque(connection).takeUnretainedValue()
    let wanted = length.pointee
    var got = 0
    while got < wanted {
        let count = Darwin.read(channel.socket, data + got, wanted - got)
        if count > 0 {
            got += count
            continue
        }
        if count == 0 {
            length.pointee = got
            return errSSLClosedGraceful
        }
        if errno == EINTR { continue }
        length.pointee = got
        return errno == EAGAIN ? errSSLWouldBlock : errSSLClosedAbort
    }
    length.pointee = got
    return noErr
}

/// Writes all of it or fails: packets are small, so waiting for room is rare and short.
private let phoneTLSWrite: SSLWriteFunc = { connection, data, length in
    let channel = Unmanaged<PhoneTLS>.fromOpaque(connection).takeUnretainedValue()
    let wanted = length.pointee
    var sent = 0
    let deadline = Date().addingTimeInterval(5)
    while sent < wanted {
        let count = Darwin.write(channel.socket, data + sent, wanted - sent)
        if count > 0 {
            sent += count
            continue
        }
        if count < 0, errno == EINTR { continue }
        if count < 0, errno == EAGAIN, PhoneSocket.wait(channel.socket, for: Int16(POLLOUT), until: deadline) { continue }
        break
    }
    length.pointee = sent
    return sent == wanted ? noErr : errSSLClosedAbort
}

/// One encrypted connection on a socket. Not for two threads at once: whoever owns it calls it from one queue.
final class PhoneTLS {
    enum Role { case client, server }
    enum Read { case data(Data), nothing, closed }

    let socket: Int32
    private let context: SSLContext
    /// The other side's certificate, once the handshake has seen it.
    private(set) var peerCertificate: Data?
    private var isClosed = false

    init?(socket: Int32, role: Role, identity: SecIdentity) {
        guard let context = SSLCreateContext(nil, role == .server ? .serverSide : .clientSide, .streamType) else { return nil }
        self.socket = socket
        self.context = context
        PhoneSocket.setBlocking(socket, false)
        SSLSetIOFuncs(context, phoneTLSRead, phoneTLSWrite)
        SSLSetConnection(context, Unmanaged.passUnretained(self).toOpaque())
        SSLSetProtocolVersionMin(context, .tlsProtocol12)
        SSLSetProtocolVersionMax(context, .tlsProtocol12)
        guard SSLSetCertificate(context, [identity] as CFArray) == noErr else { return nil }
        if role == .server {
            SSLSetClientSideAuthenticate(context, .alwaysAuthenticate)      // the phone's certificate is what gets remembered
            SSLSetSessionOption(context, .breakOnClientAuth, true)
        } else {
            SSLSetSessionOption(context, .breakOnServerAuth, true)
        }
    }

    /// `accept` is shown the other side's certificate and decides: nobody else vouches for it.
    func handshake(timeout: TimeInterval, accept: (Data) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let status = SSLHandshake(context)
            switch status {
            case noErr:
                return peerCertificate != nil
            case errSSLWouldBlock:
                guard PhoneSocket.wait(socket, for: Int16(POLLIN), until: deadline) else { return false }
            case errSSLPeerAuthCompleted:
                var trust: SecTrust?
                SSLCopyPeerTrust(context, &trust)
                guard let trust, let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return false }
                let certificate = SecCertificateCopyData(leaf) as Data
                guard accept(certificate) else { return false }
                peerCertificate = certificate
            default:
                return false
            }
        }
    }

    /// Whatever has arrived, without waiting.
    func read() -> Read {
        if isClosed { return .closed }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            var processed = 0
            let status = SSLRead(context, &buffer, buffer.count, &processed)
            if processed > 0 { out.append(buffer, count: processed) }
            if status == noErr {
                if processed > 0 { continue }
                break
            }
            if status != errSSLWouldBlock { isClosed = true }
            break
        }
        if !out.isEmpty { return .data(out) }
        return isClosed ? .closed : .nothing
    }

    /// The next line, waited for: the one a device sends about itself right after the handshake.
    func line(from lines: inout PhoneLines, timeout: TimeInterval, limit: Int) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let line = lines.next() { return line }
            if lines.buffer.count > limit { return nil }
            switch read() {
            case .data(let data): lines.add(data)
            case .closed: return nil
            case .nothing: guard PhoneSocket.wait(socket, for: Int16(POLLIN), until: deadline) else { return nil }
            }
        }
    }

    /// Exactly `count` bytes, waited for (a file the phone hands over).
    func bytes(_ count: Int, timeout: TimeInterval) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        var out = Data()
        while out.count < count {
            switch read() {
            case .data(let data): out.append(data)
            case .closed: return out.count >= count ? out.prefix(count) : nil
            case .nothing: guard PhoneSocket.wait(socket, for: Int16(POLLIN), until: deadline) else { return nil }
            }
        }
        return out.prefix(count)
    }

    @discardableResult
    func write(_ data: Data) -> Bool {
        guard !isClosed, !data.isEmpty else { return !isClosed }
        var offset = 0
        while offset < data.count {
            var processed = 0
            let status = data.withUnsafeBytes { SSLWrite(context, $0.baseAddress! + offset, data.count - offset, &processed) }
            offset += processed
            if status != noErr {
                isClosed = true
                return false
            }
        }
        return true
    }

    /// Says goodbye; the socket itself is closed by whoever opened it.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        SSLClose(context)
    }
}

/// The few socket calls the link needs, in one place.
enum PhoneSocket {
    static func setBlocking(_ socket: Int32, _ blocking: Bool) {
        let flags = fcntl(socket, F_GETFL)
        _ = fcntl(socket, F_SETFL, blocking ? flags & ~O_NONBLOCK : flags | O_NONBLOCK)
    }

    static func option(_ socket: Int32, _ level: Int32, _ name: Int32, _ value: Int32) {
        var value = value
        setsockopt(socket, level, name, &value, socklen_t(MemoryLayout<Int32>.size))
    }

    /// A connection that is told when the other side has gone quiet for about a minute, and never raises a signal.
    static func tune(_ socket: Int32) {
        option(socket, SOL_SOCKET, SO_NOSIGPIPE, 1)
        option(socket, IPPROTO_TCP, TCP_NODELAY, 1)
        option(socket, SOL_SOCKET, SO_KEEPALIVE, 1)
        option(socket, IPPROTO_TCP, TCP_KEEPALIVE, 30)
        option(socket, IPPROTO_TCP, TCP_KEEPINTVL, 10)
        option(socket, IPPROTO_TCP, TCP_KEEPCNT, 3)
    }

    /// false: the time ran out.
    static func wait(_ socket: Int32, for events: Int16, until deadline: Date) -> Bool {
        while true {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { return false }
            var item = pollfd(fd: socket, events: events, revents: 0)
            let result = poll(&item, 1, Int32(min(left, 3_600) * 1000))
            if result > 0 { return true }
            if result == 0 { return false }
            if errno != EINTR { return false }
        }
    }

    static func address(_ host: String, _ port: UInt16) -> sockaddr_in? {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return nil }
        return address
    }

    static func host(_ address: sockaddr_in) -> String {
        var address = address
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &address.sin_addr, &text, socklen_t(INET_ADDRSTRLEN))
        return String(cString: text)
    }

    static func bind(_ socket: Int32, _ host: String, _ port: UInt16) -> Bool {
        guard var address = address(host, port) else { return false }
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }

    /// A TCP connection, or nil when it could not be made in time.
    static func connect(_ host: String, _ port: UInt16, timeout: TimeInterval) -> Int32? {
        guard var address = address(host, port) else { return nil }
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return nil }
        setBlocking(socket, false)
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if result != 0 {
            guard errno == EINPROGRESS, wait(socket, for: Int16(POLLOUT), until: Date().addingTimeInterval(timeout)) else {
                Darwin.close(socket)
                return nil
            }
            var problem: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(socket, SOL_SOCKET, SO_ERROR, &problem, &size)
            guard problem == 0 else {
                Darwin.close(socket)
                return nil
            }
        }
        tune(socket)
        return socket
    }

    /// One line of plain text, a byte at a time so that nothing after the line break is taken with it.
    static func plainLine(_ socket: Int32, timeout: TimeInterval, limit: Int) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        var line = Data()
        var byte: UInt8 = 0
        while line.count <= limit {
            let count = Darwin.read(socket, &byte, 1)
            if count == 1 {
                if byte == 10 { return line }
                line.append(byte)
            } else if count == 0 {
                return nil
            } else if errno == EAGAIN {
                guard wait(socket, for: Int16(POLLIN), until: deadline) else { return nil }
            } else if errno != EINTR {
                return nil
            }
        }
        return nil
    }

    static func writeAll(_ socket: Int32, _ data: Data, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var sent = 0
        while sent < data.count {
            let count = data.withUnsafeBytes { Darwin.write(socket, $0.baseAddress! + sent, data.count - sent) }
            if count > 0 {
                sent += count
            } else if count < 0, errno == EAGAIN {
                guard wait(socket, for: Int16(POLLOUT), until: deadline) else { return false }
            } else if !(count < 0 && errno == EINTR) {
                return false
            }
        }
        return true
    }

    /// 10.x, 172.16–31.x, 192.168.x, 169.254.x, 100.64–127.x (a private overlay network) and this Mac itself:
    /// the networks a phone can be on beside it.
    static func isPrivate(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31), (100, 64...127): return true
        default: return false
        }
    }
}
