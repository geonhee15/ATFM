import Foundation

/// Something bytes go through to a phone and come back from: a Bluetooth serial channel (`PhoneRadioPipe`).
/// Everything about it happens on the main queue.
protocol PhonePipe: AnyObject {
    /// The Bluetooth address of the other end.
    var peer: String { get }
    var onData: ((Data) -> Void)? { get set }
    /// The other end, or the radio, ended it.
    var onClose: (() -> Void)? { get set }
    func write(_ data: Data)
    /// Ends it without a word to `onClose`.
    func close()
}

/// Where such pipes come from: the Mac's Bluetooth (`PhoneRadio`), or — in scratch runs — a stand-in on this
/// Mac's own address (`PhoneLoop`).
protocol PhoneAir: AnyObject {
    /// A phone connected to this Mac.
    var onPipe: ((PhonePipe) -> Void)? { get set }
    /// A device this Mac is paired with at the Bluetooth level has just come into reach.
    var onNear: ((String) -> Void)? { get set }
    /// Makes sure phones can connect, and says how things stand. Asked again and again.
    func start() -> PhoneBlueState
    func stop()
    /// The Bluetooth addresses of paired devices that could be a phone running KDE Connect.
    func candidates() -> [String]
    /// Connects to the KDE Connect service of the device at that address. nil: there is none, or it is not in reach.
    func dial(_ address: String, done: @escaping (PhonePipe?) -> Void)
}

enum PhoneBlueState: Equatable {
    case off
    case on
    /// The Mac's Bluetooth is switched off.
    case noPower
    /// macOS has not been told yet whether ATFM may use Bluetooth.
    case asking
    /// macOS has been told that it may not.
    case denied
}

/// The streams of one Bluetooth connection: lines of packets on the main one, a file on each of the others.
final class PhoneWire {
    static let mostFiles = 8
    static let mostWaiting = 1 << 20

    let pipe: PhonePipe
    var peer: String { pipe.peer }
    var onLine: ((Data) -> Void)?
    var onClose: (() -> Void)?
    private var mux = PhoneMux()
    private var lines = PhoneLines()
    private var files: [UUID: File] = [:]
    private var order: [UUID] = []
    private(set) var isOver = false
    /// Nothing is said, not even in answer, before the version has been: the phone ends a connection that starts with anything else.
    private var hasStarted = false
    private var early = Data()
    /// Bytes for the phone that it has not made room for yet.
    var waiting: Int { mux.waiting() }

    private struct File {
        var data = Data()
        var isWhole = false
        /// Too big, or nobody came for it in time: what still arrives is taken and thrown away.
        var isLost = false
        var wanted: (size: Int, done: (Data?) -> Void)?
    }

    init(pipe: PhonePipe) {
        self.pipe = pipe
        pipe.onClose = { [weak self] in self?.finish() }
        pipe.onData = { [weak self] data in self?.took(data) }
    }

    deinit {
        if !isOver { pipe.close() }
    }

    /// The first words: the version, and room for the phone's first packets.
    func start() {
        guard !isOver, !hasStarted else { return }
        hasStarted = true
        pipe.write(mux.start())
        if !early.isEmpty {
            let data = early
            early = Data()
            took(data)
        }
    }

    func send(_ line: Data) {
        guard !isOver else { return }
        let out = mux.write(line)
        if !out.isEmpty { pipe.write(out) }
        if mux.waiting() > Self.mostWaiting { close() }       // the phone has stopped reading
    }

    /// The file a packet came with: all of it, once it is here. nil: it did not come, or it is not what was promised.
    func fetch(_ id: UUID, size: Int, done: @escaping (Data?) -> Void) {
        guard !isOver, size > 0, size <= PhoneLan.payloadLimit, var file = files[id], file.wanted == nil, !file.isLost else { return done(nil) }
        if file.isWhole || file.data.count >= size { return hand(id, file, size, done) }
        file.wanted = (size, done)
        files[id] = file
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, var late = self.files[id], let wanted = late.wanted else { return }
            late.wanted = nil
            late.isLost = true
            late.data = Data()
            self.files[id] = late
            wanted.done(nil)
        }
    }

    /// Nobody wants that file: what arrives of it is taken (the phone sends nothing else until it is through) and dropped.
    func skip(_ id: UUID) {
        guard var file = files[id], file.wanted == nil else { return }
        if file.isWhole {
            files[id] = nil
            order.removeAll { $0 == id }
        } else {
            file.isLost = true
            file.data = Data()
            files[id] = file
        }
    }

    func close() {
        guard !isOver else { return }
        let pipe = self.pipe
        finish()
        pipe.close()
    }

    private func finish() {
        guard !isOver else { return }
        isOver = true
        pipe.onData = nil
        pipe.onClose = nil
        let waiters = files.values.compactMap { $0.wanted?.done }
        files = [:]
        order = []
        let done = onClose
        onClose = nil
        onLine = nil
        for waiter in waiters { waiter(nil) }
        done?()
    }

    private func took(_ data: Data) {
        guard !isOver else { return }
        guard hasStarted else {
            early.append(data)
            if early.count > 1 << 16 { close() }
            return
        }
        let (events, out) = mux.take(data)
        if !out.isEmpty { pipe.write(out) }
        for event in events {
            switch event {
            case .data(let id, let bytes) where id == PhoneMux.main: lines.add(bytes)
            case .data(let id, let bytes): add(bytes, to: id)
            case .opened(let id):
                files[id] = File()
                order.append(id)
                if order.count > Self.mostFiles, let old = files.removeValue(forKey: order.removeFirst()) { old.wanted?.done(nil) }
            case .closed(let id):
                guard var file = files[id] else { break }
                if file.isLost {
                    files[id] = nil
                    order.removeAll { $0 == id }
                    break
                }
                file.isWhole = true
                files[id] = file
                if let wanted = file.wanted { hand(id, file, wanted.size, wanted.done) }
            }
        }
        while !isOver, let line = lines.next() { onLine?(line) }
        if !isOver, mux.isBroken || lines.isTooLong { close() }
    }

    private func add(_ bytes: Data, to id: UUID) {
        guard var file = files[id], !file.isLost else { return }
        file.data.append(bytes)
        if file.data.count > PhoneLan.payloadLimit {
            let wanted = file.wanted
            file = File(isLost: true)
            files[id] = file
            wanted?.done(nil)
            return
        }
        files[id] = file
        if let wanted = file.wanted, file.data.count >= wanted.size { hand(id, file, wanted.size, wanted.done) }
    }

    private func hand(_ id: UUID, _ file: File, _ size: Int, _ done: (Data?) -> Void) {
        files[id] = nil
        order.removeAll { $0 == id }
        done(file.data.count >= size ? Data(file.data.prefix(size)) : nil)
    }
}

/// Over Bluetooth: packets are lines on the main stream of a `PhoneWire`. Nothing is encrypted by ATFM here —
/// the Bluetooth pairing of the two devices does that.
final class PhoneBlueLink: PhoneLink {
    private let wire: PhoneWire
    /// What is said while the phone is not listening yet (see `PhoneBlue.hold`).
    private var held: [Data]?
    private var isOver = false
    /// For whoever made the link: it is over, also when it was thrown away quietly.
    var ended: (() -> Void)?

    override var carrier: Carrier { .bluetooth }

    init(who: PhoneWho, address: String, certificate: Data, wire: PhoneWire, hold: TimeInterval) {
        self.wire = wire
        held = hold > 0 ? [] : nil
        super.init(who: who, address: address, certificate: certificate)
        wire.onLine = { [weak self] line in
            guard let self, let packet = PhonePacket(line: line) else { return }
            self.onPacket?(packet)
        }
        wire.onClose = { [weak self] in self?.finish() }
        if hold > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [weak self] in self?.release() } }
    }

    private func release() {
        guard let lines = held, !isOver else { return }
        if wire.waiting > 0 {           // this Mac's own card has not even left yet: the wait starts when it has
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.release() }
            return
        }
        held = nil
        for line in lines { wire.send(line) }
    }

    override func send(_ packet: PhonePacket) {
        guard !isOver else { return }
        let line = packet.asciiLine
        if held != nil { held?.append(line) } else { wire.send(line) }
    }

    override func close(quietly: Bool = false) {
        if quietly {
            onClose = nil
            onPacket = nil
        }
        if wire.isOver { finish() } else { wire.close() }
    }

    func fetch(_ id: UUID, size: Int, done: @escaping (Data?) -> Void) {
        wire.fetch(id, size: size, done: done)
    }

    func skip(_ id: UUID) { wire.skip(id) }

    private func finish() {
        guard !isOver else { return }
        isOver = true
        held = nil
        let over = ended
        ended = nil
        let done = onClose
        onClose = nil
        onPacket = nil
        over?()
        done?()
    }
}

/// The phone over Bluetooth, for places where the Wi-Fi keeps devices apart (a school, a café): the same KDE
/// Connect packets, over a serial channel between two devices that are paired at the Bluetooth level.
///
/// Either side may connect: this Mac to the service the phone app offers, or the phone to the one ATFM offers.
/// Whoever was connected to says who it is first, the other answers, and from then on it is a link like any
/// other. There is no TLS here, so nothing proves that the other end holds the key of the certificate it shows:
/// what stands in for that is the Bluetooth pairing, and that a paired phone is only listened to at the
/// Bluetooth address it had when it was first seen.
final class PhoneBlue {
    static let service = UUID(uuidString: "185f3df4-3268-4e3f-9fca-d4d5059915bd")!

    enum Refusal {
        case certificate, address
    }

    private let air: PhoneAir
    private let keys: PhoneKeys
    private let name: String
    private let type: String
    /// Before the first word on a new connection. The phone app waits as long "to let Bluetooth initialize".
    private let settle: TimeInterval
    /// After this Mac has answered a phone it called, nothing more is said for this long: the phone app reads
    /// the answer through a reader that may swallow whatever comes right behind it.
    private let hold: TimeInterval

    var onLink: ((PhoneLink) -> Void)?
    var onRefused: ((String, Refusal) -> Void)?
    var onState: ((PhoneBlueState) -> Void)?
    private(set) var state = PhoneBlueState.off

    private var isRunning = false
    private var pins: [String: Data] = [:]
    /// Paired phone → the Bluetooth address it was first seen at.
    private var homes: [String: String] = [:]
    /// Paired phones that are not connected in any way.
    private var away: Set<String> = []
    private var open = false
    /// Connections on which nobody has said who they are yet.
    private var calls: [ObjectIdentifier: (wire: PhoneWire, timer: DispatchWorkItem)] = [:]
    private var live: [String: Int] = [:]
    private var dialing: Set<String> = []
    private var tried: [String: (at: Date, misses: Int)] = [:]
    private var check: DispatchWorkItem?

    init(air: PhoneAir, keys: PhoneKeys, name: String, type: String, settle: TimeInterval = 0.5, hold: TimeInterval = 1) {
        self.air = air
        self.keys = keys
        self.name = name
        self.type = type
        self.settle = settle
        self.hold = hold
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        air.onPipe = { [weak self] pipe in self?.begin(pipe, dialed: false) }
        air.onNear = { [weak self] address in self?.near(address) }
        look(tries: 0)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        check?.cancel()
        check = nil
        air.onPipe = nil
        air.onNear = nil
        for call in calls.values {
            call.timer.cancel()
            call.wire.close()
        }
        calls = [:]
        air.stop()
        dialing = []
        tried = [:]
        set(.off)
    }

    func update(pins: [String: Data], homes: [String: String], linked: Set<String>, open: Bool) {
        self.pins = pins
        self.homes = homes
        away = Set(pins.keys).subtracting(linked)
        self.open = open
    }

    private func set(_ now: PhoneBlueState) {
        guard now != state else { return }
        state = now
        onState?(now)
    }

    /// Until Bluetooth can be used (it is switched off, or macOS is still asking), it is looked at again every few
    /// seconds; after five minutes once a minute.
    private func look(tries: Int) {
        guard isRunning else { return }
        set(air.start())
        check?.cancel()
        check = nil
        guard state != .on else { return dial(eager: true) }
        let item = DispatchWorkItem { [weak self] in self?.look(tries: tries + 1) }
        check = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (tries < 60 ? 5 : 60), execute: item)
    }

    // MARK: Calling the phone

    /// Tries the phones that are not connected. `eager`: somebody asked for it, or something has just changed (the
    /// Mac woke up, the network changed, the phone came into reach). Otherwise it is tried rarely, and more rarely
    /// the longer it has not worked: every try keeps the radio busy for seconds when the phone is not there.
    func dial(eager: Bool = false, only: String? = nil) {
        guard isRunning else { return }
        if check == nil {
            set(air.start())
            if state != .on { return look(tries: 0) }
        }
        guard state == .on else { return }
        var targets = Set(away.compactMap { homes[$0] })
        // A phone this Mac has not met over Bluetooth yet could be any of the paired devices: they are only tried while
        // somebody is setting a phone up, or when something has just happened — never on the slow beat.
        if open || (eager && away.contains(where: { homes[$0] == nil })) { targets.formUnion(air.candidates()) }
        if let only { targets = targets.contains(only) ? [only] : [] }
        let now = Date()
        for address in targets where live[address] == nil && !dialing.contains(address) && !calls.values.contains(where: { $0.wire.peer == address }) {
            let known = homes.values.contains(address)
            if let last = tried[address] {
                let first: TimeInterval = known ? 120 : 30
                let wait = eager ? 10 : min(900, first * pow(2, Double(min(last.misses, 5) - 1)))
                if now.timeIntervalSince(last.at) < wait { continue }
            }
            tried[address] = (now, (tried[address]?.misses ?? 0) + 1)
            dialing.insert(address)
            air.dial(address) { [weak self] pipe in
                guard let self, self.isRunning, self.dialing.remove(address) != nil, let pipe else {
                    pipe?.close()
                    return
                }
                self.begin(pipe, dialed: true)
            }
        }
    }

    /// The phone has come into reach (it may be looking for this Mac right now). It is given a moment to connect
    /// by itself; if it has not, it is called.
    private func near(_ address: String) {
        guard isRunning, state == .on, live[address] == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.dial(eager: true, only: address) }
    }

    // MARK: Who is it?

    private var card: Data {
        PhoneWho.packet(id: keys.deviceID, name: name, type: type, certificate: keys.pem).asciiLine
    }

    private func begin(_ pipe: PhonePipe, dialed: Bool) {
        guard isRunning, calls.count < 6 else { return pipe.close() }
        let wire = PhoneWire(pipe: pipe)
        let key = ObjectIdentifier(wire)
        let timer = DispatchWorkItem { [weak wire] in wire?.close() }
        calls[key] = (wire, timer)
        wire.onClose = { [weak self] in
            self?.calls[key]?.timer.cancel()
            self?.calls[key] = nil
        }
        wire.onLine = { [weak self, weak wire] line in
            guard let self, let wire else { return }
            self.introduced(line, by: wire, dialed: dialed)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timer)
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [weak self, weak wire] in
            guard let self, let wire, self.calls[key] != nil else { return }
            wire.start()
            if !dialed { wire.send(self.card) }           // whoever was connected to speaks first
        }
    }

    private func introduced(_ line: Data, by wire: PhoneWire, dialed: Bool) {
        let key = ObjectIdentifier(wire)
        guard let call = calls[key] else { return }
        guard let packet = PhonePacket(line: line), let who = PhoneWho(packet: packet), who.id != keys.deviceID,
              let certificate = packet.string("certificate").flatMap(PhoneKeys.certificate(pem:)),
              PhoneKeys.commonName(of: certificate) == who.id else { return wire.close() }
        let address = wire.peer
        if let pin = pins[who.id] {
            guard pin == certificate else {
                wire.close()
                onRefused?(who.id, .certificate)
                return
            }
            if let home = homes[who.id], home != address {
                wire.close()
                onRefused?(who.id, .address)
                return
            }
        } else if !open {
            return wire.close()
        }
        call.timer.cancel()
        calls[key] = nil
        if dialed { wire.send(card) }
        let link = PhoneBlueLink(who: who, address: address, certificate: certificate, wire: wire, hold: dialed ? hold : 0)
        live[address, default: 0] += 1
        let since = Date()
        link.ended = { [weak self] in
            guard let self else { return }
            let left = (self.live[address] ?? 1) - 1
            self.live[address] = left > 0 ? left : nil
            // A link that held is a phone that is there: the next try may come soon. One that fell apart at once is not.
            if Date().timeIntervalSince(since) >= 60 { self.tried[address] = nil }
        }
        if let take = onLink { take(link) } else { link.close(quietly: true) }
    }
}
