import Foundation

/// Where the link to the phone lives.
struct PhoneNet {
    var host: String
    var udpPort: UInt16
    var tcpPorts: ClosedRange<UInt16>
    /// nil: every network this Mac is on. A test run names the one place it announces itself to.
    var announceTo: [(host: String, port: UInt16)]?

    var isReal: Bool { announceTo == nil }

    static let lan = PhoneNet(host: "0.0.0.0", udpPort: 1716, tcpPorts: 1716...1764, announceTo: nil)

    /// "<udp>,<tcp>,<the other side's udp>": this Mac alone, on ports of its own (ATFM_DEBUG_PHONE_NET).
    static func scratch(_ spec: String?) -> PhoneNet? {
        guard let parts = spec?.split(separator: ",").map({ UInt16($0) }), parts.count == 3,
              let udp = parts[0], let tcp = parts[1], let other = parts[2], tcp < 65_000 else { return nil }
        return PhoneNet(host: "127.0.0.1", udpPort: udp, tcpPorts: tcp...(tcp + 4), announceTo: [("127.0.0.1", other)])
    }
}

/// An encrypted connection to one device that has said who it is.
/// A connection to a phone that has said who it is. How the packets travel is up to the kind of connection:
/// `PhoneLanLink` over the network, `PhoneBlueLink` over Bluetooth.
class PhoneLink {
    enum Carrier {
        case lan, bluetooth
    }

    let who: PhoneWho
    /// Where the phone is: an IP address on the network, a Bluetooth address over Bluetooth.
    let address: String
    let certificate: Data
    var carrier: Carrier { .lan }
    /// Both are set and called on the main queue.
    var onPacket: ((PhonePacket) -> Void)?
    var onClose: (() -> Void)?

    init(who: PhoneWho, address: String, certificate: Data) {
        self.who = who
        self.address = address
        self.certificate = certificate
    }

    func start() {}
    func send(_ packet: PhonePacket) {}
    /// Ends it. `quietly`: nobody is told (the link is being thrown away, not lost).
    func close(quietly: Bool = false) {}
}

/// Over the network: one TLS connection.
final class PhoneLanLink: PhoneLink {
    private let tls: PhoneTLS
    private let socket: Int32
    private let queue = DispatchQueue(label: "atfm.phone.link")
    private var lines: PhoneLines
    private var source: DispatchSourceRead?
    private var isOver = false

    init(who: PhoneWho, address: String, certificate: Data, tls: PhoneTLS, socket: Int32, rest: PhoneLines) {
        self.tls = tls
        self.socket = socket
        lines = rest
        super.init(who: who, address: address, certificate: certificate)
    }

    deinit {
        guard !isOver else { return }
        if let source { source.cancel() } else { Darwin.close(socket) }
    }

    override func start() {
        queue.async {
            let source = DispatchSource.makeReadSource(fileDescriptor: self.socket, queue: self.queue)
            source.setEventHandler { [weak self] in self?.drain() }
            source.setCancelHandler { [socket = self.socket] in Darwin.close(socket) }
            self.source = source
            source.resume()
            self.drain()            // what came in right behind the handshake is already here
        }
    }

    private func drain() {
        guard !isOver else { return }
        var closed = false
        reading: while true {
            switch tls.read() {
            case .data(let data): lines.add(data)
            case .closed:
                closed = true
                break reading
            case .nothing: break reading
            }
        }
        while let line = lines.next() {
            guard let packet = PhonePacket(line: line) else { continue }
            DispatchQueue.main.async { [weak self] in self?.onPacket?(packet) }
        }
        if closed || lines.isTooLong { finish() }
    }

    private func finish() {
        guard !isOver else { return }
        isOver = true
        tls.close()
        if let source { source.cancel() } else { Darwin.close(socket) }
        source = nil
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let done = self.onClose
            self.onClose = nil
            self.onPacket = nil
            done?()
        }
    }

    override func send(_ packet: PhonePacket) {
        let line = packet.line
        queue.async { [weak self] in
            guard let self, !self.isOver else { return }
            if !self.tls.write(line) { self.finish() }
        }
    }

    override func close(quietly: Bool = false) {
        if quietly {
            onClose = nil
            onPacket = nil
        }
        queue.async { self.finish() }
    }
}

/// The local network side of the phone link: says "here I am" over UDP, answers phones that call and calls phones
/// that announce themselves, and hands over connections that are encrypted and know who is at the other end.
///
/// What runs when: nothing until `start`. After it, two sockets wait in the kernel (no timer, no polling); a
/// connection is one more socket that is read when something arrives.
final class PhoneLan {
    let net: PhoneNet
    private let keys: PhoneKeys
    private let name: String
    private let type: String
    private let queue = DispatchQueue(label: "atfm.phone.lan")
    private let work = DispatchQueue(label: "atfm.phone.work", attributes: .concurrent)
    private var udp: Int32 = -1
    private var tcp: Int32 = -1
    private var udpSource: DispatchSourceRead?
    private var tcpSource: DispatchSourceRead?
    private(set) var tcpPort: UInt16 = 0

    private let lock = NSLock()
    /// The certificates of the devices that are paired.
    private var pins: [String: Data] = [:]
    private var linked: Set<String> = []
    private var connecting: [String: Int] = [:]
    /// Devices nobody has paired with are let in (somebody is pairing right now).
    private var open = false
    private var seen: [String: Date] = [:]

    /// All three are called on the main queue.
    var onLink: ((PhoneLink) -> Void)?
    /// A paired device showed a certificate other than the one remembered.
    var onRefused: ((String) -> Void)?
    /// true: "here I am" does not get out at all (the Local Network permission, most likely).
    var onMuted: ((Bool) -> Void)?

    static let payloadLimit = 4 * 1024 * 1024
    private static let identityLimit = 512 * 1024
    private static let mostAtOnce = 8

    init(net: PhoneNet, keys: PhoneKeys, name: String, type: String) {
        self.net = net
        self.keys = keys
        self.name = name
        self.type = type
    }

    deinit { stop() }

    /// false: the ports are taken.
    func start() -> Bool {
        guard udp < 0 else { return true }
        let udp = socket(AF_INET, SOCK_DGRAM, 0)
        let tcp = socket(AF_INET, SOCK_STREAM, 0)
        guard udp >= 0, tcp >= 0 else { return false }
        for option in [SO_REUSEADDR, SO_REUSEPORT, SO_BROADCAST, SO_NOSIGPIPE] { PhoneSocket.option(udp, SOL_SOCKET, option, 1) }
        PhoneSocket.option(tcp, SOL_SOCKET, SO_REUSEADDR, 1)
        var port: UInt16 = 0
        if PhoneSocket.bind(udp, net.host, net.udpPort) {
            for candidate in net.tcpPorts where PhoneSocket.bind(tcp, net.host, candidate) {
                port = candidate
                break
            }
        }
        guard port != 0, listen(tcp, 8) == 0 else {
            Darwin.close(udp)
            Darwin.close(tcp)
            return false
        }
        PhoneSocket.setBlocking(udp, false)
        PhoneSocket.setBlocking(tcp, false)
        self.udp = udp
        self.tcp = tcp
        tcpPort = port
        let udpSource = DispatchSource.makeReadSource(fileDescriptor: udp, queue: queue)
        udpSource.setEventHandler { [weak self] in self?.datagrams(udp) }
        udpSource.setCancelHandler { Darwin.close(udp) }
        let tcpSource = DispatchSource.makeReadSource(fileDescriptor: tcp, queue: queue)
        tcpSource.setEventHandler { [weak self] in self?.calls(tcp) }
        tcpSource.setCancelHandler { Darwin.close(tcp) }
        self.udpSource = udpSource
        self.tcpSource = tcpSource
        udpSource.resume()
        tcpSource.resume()
        return true
    }

    func stop() {
        udpSource?.cancel()
        tcpSource?.cancel()
        udpSource = nil
        tcpSource = nil
        udp = -1
        tcp = -1
        tcpPort = 0
        lock.lock()
        linked = []
        connecting = [:]
        seen = [:]
        lock.unlock()
    }

    /// Who is paired, who is connected right now, and whether strangers are let in.
    func update(pins: [String: Data], linked: Set<String>, open: Bool) {
        lock.lock()
        self.pins = pins
        self.linked = linked
        self.open = open
        lock.unlock()
    }

    private func pinned(_ id: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return pins[id]
    }

    /// Whether to go on with a device. A phone that calls is always heard out when it is known (it may be
    /// replacing a connection that died without a word); one that only announced itself is called once.
    private func admit(_ id: String, called: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard pins[id] != nil || open, connecting.values.reduce(0, +) < Self.mostAtOnce else { return false }
        if !called {
            if linked.contains(id) || connecting[id] != nil { return false }
            if let last = seen[id], Date().timeIntervalSince(last) < 1 { return false }
        }
        seen[id] = Date()
        connecting[id, default: 0] += 1
        return true
    }

    private func release(_ id: String) {
        lock.lock()
        if let count = connecting[id] { connecting[id] = count > 1 ? count - 1 : nil }
        lock.unlock()
    }

    // MARK: Here I am

    /// The addresses this Mac has on the networks around it.
    static func addresses(broadcast: Bool = false) -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found: [String] = []
        var item = list
        while let entry = item {
            item = entry.pointee.ifa_next
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & IFF_LOOPBACK == 0,
                  let own = entry.pointee.ifa_addr, own.pointee.sa_family == sa_family_t(AF_INET),
                  let wanted = broadcast ? entry.pointee.ifa_dstaddr : own else { continue }
            let host = wanted.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { PhoneSocket.host($0.pointee) }
            if PhoneSocket.isPrivate(host), !found.contains(host) { found.append(host) }
        }
        return found
    }

    /// One small datagram to everybody on the network, and to the addresses phones were last seen at.
    func announce(to known: [String] = []) {
        queue.async {
            guard self.udp >= 0 else { return }
            let data = PhoneWho.packet(id: self.keys.deviceID, name: self.name, type: self.type, tcpPort: Int(self.tcpPort)).line
            var targets = self.net.announceTo ?? []
            if self.net.isReal {
                for host in Self.addresses(broadcast: true) + known.filter(PhoneSocket.isPrivate) where !targets.contains(where: { $0.host == host }) {
                    targets.append((host, self.net.udpPort))
                }
            }
            var failed = 0
            for target in targets {
                guard var address = PhoneSocket.address(target.host, target.port) else { continue }
                let sent = data.withUnsafeBytes { bytes in
                    withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(self.udp, bytes.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                }
                if sent < 0 { failed += 1 }
            }
            let muted = !targets.isEmpty && failed == targets.count
            DispatchQueue.main.async { self.onMuted?(muted) }
        }
    }

    // MARK: A phone announces itself

    private func datagrams(_ udp: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            var from = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(udp, &buffer, buffer.count, 0, $0, &size) } }
            guard count > 0 else { return }
            let host = PhoneSocket.host(from)
            guard !net.isReal || PhoneSocket.isPrivate(host), let packet = PhonePacket(line: Data(buffer[0..<count])), let who = PhoneWho(packet: packet),
                  who.id != keys.deviceID, let port = who.tcpPort, net.isReal ? (1716...1764).contains(port) : (1...65_535).contains(port),
                  admit(who.id, called: false) else { continue }
            work.async { self.call(who, host: host, port: UInt16(port)) }
        }
    }

    /// ATFM calls: it says who it is in plain text, then speaks TLS as the server.
    private func call(_ who: PhoneWho, host: String, port: UInt16) {
        guard let socket = PhoneSocket.connect(host, port, timeout: 5) else { return release(who.id) }
        let hello = PhoneWho.packet(id: keys.deviceID, name: name, type: type, tcpPort: Int(tcpPort), target: who).line
        guard PhoneSocket.writeAll(socket, hello, timeout: 5) else {
            Darwin.close(socket)
            return release(who.id)
        }
        secure(socket, role: .server, who: who, host: host)
    }

    // MARK: A phone calls

    private func calls(_ tcp: Int32) {
        while true {
            var from = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let socket = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(tcp, $0, &size) } }
            guard socket >= 0 else { return }
            let host = PhoneSocket.host(from)
            guard !net.isReal || PhoneSocket.isPrivate(host) else {
                Darwin.close(socket)
                continue
            }
            PhoneSocket.tune(socket)
            PhoneSocket.setBlocking(socket, false)
            work.async { self.answer(socket, host: host) }
        }
    }

    /// The phone called: it says who it is in plain text, then ATFM speaks TLS as the client.
    private func answer(_ socket: Int32, host: String) {
        guard let line = PhoneSocket.plainLine(socket, timeout: 10, limit: Self.identityLimit), let packet = PhonePacket(line: line), let who = PhoneWho(packet: packet),
              who.id != keys.deviceID, who.target == nil || who.target == keys.deviceID, who.targetVersion == nil || who.targetVersion == PhonePacket.version,
              admit(who.id, called: true) else {
            Darwin.close(socket)
            return
        }
        secure(socket, role: .client, who: who, host: host)
    }

    // MARK: Encrypted, and sure who it is

    private func secure(_ socket: Int32, role: PhoneTLS.Role, who before: PhoneWho, host: String) {
        var link: PhoneLink?
        defer {
            release(before.id)
            if link == nil { Darwin.close(socket) }
        }
        let pin = pinned(before.id)
        var refused = false
        guard let tls = PhoneTLS(socket: socket, role: role, identity: keys.identity) else { return }
        guard tls.handshake(timeout: 10, accept: { certificate in
            if let pin, pin != certificate {
                refused = true
                return false
            }
            return true
        }), let certificate = tls.peerCertificate else {
            if refused { DispatchQueue.main.async { self.onRefused?(before.id) } }
            return
        }
        // What was said in plain text is not to be trusted: both sides say it again now that nobody can change it.
        var who = before
        var lines = PhoneLines()
        if before.version >= PhonePacket.version {
            tls.write(PhoneWho.packet(id: keys.deviceID, name: name, type: type).line)
            guard let line = tls.line(from: &lines, timeout: 10, limit: Self.identityLimit), let packet = PhonePacket(line: line), let sure = PhoneWho(packet: packet),
                  sure.id == before.id, sure.version == before.version else {
                tls.close()
                return
            }
            who = sure
            who.tcpPort = before.tcpPort
        }
        let made = PhoneLanLink(who: who, address: host, certificate: certificate, tls: tls, socket: socket, rest: lines)
        link = made
        DispatchQueue.main.async {
            if let take = self.onLink { take(made) } else { made.close(quietly: true) }
        }
    }

    // MARK: A file the phone hands over

    /// A picture that came with a packet: fetched from the port the packet names, over a connection of its own
    /// that only the same phone can answer.
    func fetch(from host: String, port: Int, size: Int, certificate: Data, done: @escaping (Data?) -> Void) {
        // Any port will do: the connection goes to the address the phone is already known at, and only that phone's certificate is accepted on it.
        guard size > 0, size <= Self.payloadLimit, (net.isReal ? 1024 : 1)...65_535 ~= port else { return done(nil) }
        work.async {
            var result: Data?
            defer {
                let data = result
                DispatchQueue.main.async { done(data) }
            }
            guard let socket = PhoneSocket.connect(host, UInt16(port), timeout: 5) else { return }
            defer { Darwin.close(socket) }
            guard let tls = PhoneTLS(socket: socket, role: .client, identity: self.keys.identity), tls.handshake(timeout: 10, accept: { $0 == certificate }) else { return }
            result = tls.bytes(size, timeout: 10)
            tls.close()
        }
    }
}
