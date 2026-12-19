import AppKit
import CryptoKit
import Foundation
import IOKit.ps
import Network
import Observation
import SystemConfiguration

struct PhoneDevice: Identifiable, Equatable {
    enum Pairing: Equatable {
        case none
        /// This Mac asked and the phone has not answered yet. `code`: what both screens show.
        case asked(code: String)
        /// The phone asked.
        case asking(code: String)
    }

    var id: String
    var name: String
    var type: String
    var isPaired: Bool
    var isLinked = false
    /// Where it was last seen on the network.
    var address: String?
    /// The Bluetooth address it was first seen at. From then on it is only listened to there.
    var bluetooth: String?
    /// Connected, and only over Bluetooth.
    var overBluetooth = false
    var battery: PhoneBattery?
    var signal: PhoneSignal?
    var pairing = Pairing.none
}

enum PhoneCorner: String, CaseIterable, Identifiable {
    case topRight, bottomRight, topLeft, bottomLeft
    var id: String { rawValue }
    var title: String {
        switch self {
        case .topRight: return "오른쪽 위"
        case .bottomRight: return "오른쪽 아래"
        case .topLeft: return "왼쪽 위"
        case .bottomLeft: return "왼쪽 아래"
        }
    }
    var isTop: Bool { self == .topRight || self == .topLeft }
    var isRight: Bool { self == .topRight || self == .bottomRight }
}

/// Something that comes up in the corner of the screen for a moment.
struct PhoneToast: Identifiable, Equatable {
    enum Kind: Equatable {
        case notice(String)
        case call
        case pairing(String)
        case word(symbol: String, title: String, text: String)
    }

    var id: String
    var kind: Kind
    /// nil: it stays until what it is about is over.
    var until: Date?
}

/// "폰 연결": an Android phone's notifications and calls, on this Mac. The phone runs the KDE Connect app; ATFM
/// speaks its protocol itself (`PhoneLan`), so nothing else has to be installed on the Mac.
///
/// What runs when: nothing while it is switched off. Switched on, two sockets wait for the phone; a datagram that
/// says "here I am" goes out when the network changes, when the Mac wakes, and once a minute while a paired phone
/// is not connected. What the phone says stays in memory and is gone when ATFM quits.
///
/// Where the Wi-Fi keeps devices apart (a school, a café), the same packets go over Bluetooth instead (`PhoneBlue`)
/// — only when that is switched on, and only with a phone that is paired with this Mac in the Bluetooth settings.
@MainActor
@Observable
final class PhoneCenter {
    static let scratch = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] != nil
    /// How long strangers are let in after "새 폰 찾기".
    static let lookFor: TimeInterval = 600
    static let noticeStays: TimeInterval = scratch ? 60 : 7
    private static let beatEvery: TimeInterval = 60
    private static let mostFound = 12

    // MARK: Settings

    private(set) var isOn = false
    /// Also over Bluetooth, for networks on which the phone and the Mac cannot see each other.
    private(set) var usesBluetooth = false
    /// How the Mac's Bluetooth stands, while that is on.
    private(set) var blueState = PhoneBlueState.off
    /// A card in the corner when a notification arrives.
    var pops: Bool { didSet { keep(pops, "phonePops") } }
    var callPops: Bool { didSet { keep(callPops, "phoneCallPops") } }
    /// Cards name the app only (the list in the tab still says everything).
    var hidesText: Bool { didSet { keep(hidesText, "phoneHidesText") } }
    /// Whatever is playing on the Mac stops while the phone rings, and goes on afterwards.
    var pausesMusic: Bool { didSet { keep(pausesMusic, "phonePausesMusic") } }
    /// The corner of the screen the cards come up in.
    var corner: PhoneCorner { didSet { keep(corner.rawValue, "phoneCorner"); toastsChanged?() } }
    /// Apps whose notifications are listed but never come up as a card (the ones the Mac shows by itself).
    private(set) var quietApps: [String] = []

    // MARK: What is known

    /// Paired phones, and — while looking for a new one — the devices that answered.
    private(set) var devices: [PhoneDevice] = []
    private(set) var book = PhoneBook()
    private(set) var calls = PhoneCalls()
    private(set) var toasts: [PhoneToast] = []
    private(set) var trouble: String?
    /// "Here I am" does not get out (the Local Network permission, most likely).
    private(set) var isMuted = false
    /// Devices nobody has paired with are let in right now.
    private(set) var isLooking = false
    private(set) var ringerMuted = false
    /// Goes up when a picture has arrived.
    private(set) var iconCount = 0
    @ObservationIgnored private(set) var icons: [String: NSImage] = [:]

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var keys: PhoneKeys?
    @ObservationIgnored private var lan: PhoneLan?
    @ObservationIgnored private var blue: PhoneBlue?
    @ObservationIgnored private var links: [String: [PhoneLink]] = [:]
    @ObservationIgnored private var pins: [String: Data] = [:]
    @ObservationIgnored private var stamps: [String: Int] = [:]
    @ObservationIgnored private var pairTimers: [String: DispatchWorkItem] = [:]
    @ObservationIgnored private var lookTimer: DispatchWorkItem?
    @ObservationIgnored private var toastTimer: DispatchWorkItem?
    @ObservationIgnored private var announceSoon: DispatchWorkItem?
    @ObservationIgnored private var beat: Timer?
    @ObservationIgnored private var path: NWPathMonitor?
    @ObservationIgnored private var wake: NSObjectProtocol?
    @ObservationIgnored private var pausedMusic = false
    @ObservationIgnored private var lastSignal = Date.distantPast
    @ObservationIgnored private var typed: [String] = []

    /// The cards have changed.
    @ObservationIgnored var toastsChanged: (() -> Void)?
    /// An answer is about to be typed into a card.
    @ObservationIgnored var keyboardWanted: (() -> Void)?
    @ObservationIgnored private var mutedTries = 0
    /// Something else says that what is on the screen should stay private right now.
    @ObservationIgnored var hidesNow: () -> Bool = { false }
    @ObservationIgnored var musicIsPlaying: () -> Bool = { false }
    @ObservationIgnored var toggleMusic: () -> Void = {}
    @ObservationIgnored var copy: ((String) -> Void)?
    /// Debug: what happens, as it happens (scratch runs only).
    @ObservationIgnored var trace: ((String) -> Void)?

    init(directory: URL) {
        self.directory = directory.appendingPathComponent("Phone", isDirectory: true)
        let defaults = UserDefaults.standard, real = !Self.scratch
        pops = real ? defaults.object(forKey: "phonePops") as? Bool ?? true : true
        callPops = real ? defaults.object(forKey: "phoneCallPops") as? Bool ?? true : true
        hidesText = real && defaults.bool(forKey: "phoneHidesText")
        pausesMusic = real && defaults.bool(forKey: "phonePausesMusic")
        corner = (real ? defaults.string(forKey: "phoneCorner") : nil).flatMap(PhoneCorner.init(rawValue:)) ?? .bottomRight
        quietApps = real ? defaults.stringArray(forKey: "phoneQuietApps") ?? [] : []
        usesBluetooth = real ? defaults.bool(forKey: "phoneBluetooth") : ProcessInfo.processInfo.environment["ATFM_DEBUG_PHONE_BLUE"] != nil
        loadDevices()
        if FileManager.default.fileExists(atPath: self.directory.appendingPathComponent("identity.json").path) { loadKeys() }
    }

    /// Called once the app is up: goes on from where it was left.
    func resume() {
        if !Self.scratch, UserDefaults.standard.bool(forKey: "phoneOn") { setOn(true) }
    }

    private func keep(_ value: Any, _ key: String) { if !Self.scratch { UserDefaults.standard.set(value, forKey: key) } }

    func setQuiet(_ app: String, _ quiet: Bool) {
        quietApps.removeAll { $0 == app }
        if quiet { quietApps.append(app) }
        keep(quietApps, "phoneQuietApps")
    }

    /// One line about how things stand.
    var status: String {
        if !isOn { return "꺼져 있어요" }
        if let phone, phone.isLinked { return "\(phone.name)과 연결됨" + (phone.overBluetooth ? " · 블루투스" : "") }
        if lan == nil, blue == nil, !Self.scratch { return "시작하지 못했어요" }
        if let phone { return "\(phone.name)을 찾는 중 · " + (usesBluetooth ? "같은 Wi-Fi에 있거나 블루투스가 닿는 곳에 있어야 해요" : "같은 Wi-Fi에 있어야 해요") }
        return isLooking ? "폰을 기다리는 중" : "연결된 폰이 없어요"
    }

    // MARK: The address a phone is told to run when its alarm goes off

    var deviceID: String? { keys?.deviceID }
    var alarmAddress: String? { keys.map { "kdeconnect://runcommand/\($0.deviceID)/alarm" } }
    var paired: [PhoneDevice] { devices.filter(\.isPaired) }
    var found: [PhoneDevice] { devices.filter { !$0.isPaired } }
    var phone: PhoneDevice? { paired.first(where: \.isLinked) ?? paired.first }
    var isConnected: Bool { paired.contains(where: \.isLinked) }
    /// The addresses this Mac can be reached at (to type into the phone when it does not find the Mac by itself).
    var addresses: [String] { lan?.net.isReal == true ? PhoneLan.addresses() : [] }

    // MARK: On and off

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        keep(on, "phoneOn")
        if on { start() } else { stop() }
    }

    private func start() {
        trouble = nil
        let environment = ProcessInfo.processInfo.environment
        let net: PhoneNet? = Self.scratch ? PhoneNet.scratch(environment["ATFM_DEBUG_PHONE_NET"]) : PhoneNet.lan
        if Self.scratch, net == nil, environment["ATFM_DEBUG_PHONE_BLUE"] == nil { return }      // pictures of the tab: nothing is connected to at all
        if keys == nil { loadKeys() }
        guard keys != nil else {
            trouble = "이 맥의 열쇠를 만들지 못했어요"
            return
        }
        if let net { startLan(net) }
        if usesBluetooth { startBlue() }
        guard lan != nil || blue != nil else { return }
        if pins.isEmpty { look() } else { sync() }
        announce()
        if net?.isReal == true {
            let path = NWPathMonitor()
            path.pathUpdateHandler = { [weak self] _ in DispatchQueue.main.async { self?.announceLater(1.5, everyone: true) } }
            path.start(queue: .global(qos: .utility))
            self.path = path
            wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.announceLater(3, everyone: true) }      // a connection may have died in its sleep without a word
            }
        }
        tuneBeat()
    }

    private func startLan(_ net: PhoneNet) {
        guard let keys else { return }
        let lan = PhoneLan(net: net, keys: keys, name: Self.macName(), type: Self.macType())
        lan.onLink = { [weak self] link in self?.linked(link) }
        lan.onRefused = { [weak self] id in self?.refused(id) }
        lan.onMuted = { [weak self] muted in
            guard let self else { return }
            self.isMuted = muted
            // Most likely macOS is still asking whether ATFM may use the local network: tried again every few seconds
            // for five minutes, so that the phone is found the moment the answer is yes.
            if !muted { self.mutedTries = 0 } else if self.mutedTries < 60 {
                self.mutedTries += 1
                self.announceLater(5)
            }
        }
        guard lan.start() else {
            trouble = "포트 1716을 다른 앱이 쓰고 있어요. KDE Connect 같은 앱이 켜져 있으면 끄고 다시 켜 주세요."
            return
        }
        self.lan = lan
    }

    /// Bluetooth is only ever touched from here, and never in a scratch run: there a connection on this Mac's own
    /// address stands in for it.
    private func startBlue() {
        guard blue == nil, let keys else { return }
        let air: PhoneAir
        if Self.scratch {
            guard let loop = PhoneLoop(ProcessInfo.processInfo.environment["ATFM_DEBUG_PHONE_BLUE"]) else { return }
            air = loop
        } else {
            air = PhoneRadio()
        }
        let blue = PhoneBlue(air: air, keys: keys, name: Self.macName(), type: Self.macType())
        blue.onLink = { [weak self] link in MainActor.assumeIsolated { self?.linked(link) } }
        blue.onRefused = { [weak self] id, why in MainActor.assumeIsolated { self?.refused(id, bluetooth: why) } }
        blue.onState = { [weak self] state in MainActor.assumeIsolated { self?.blueState = state } }
        self.blue = blue
        sync()
        blue.start()
        blueState = blue.state
    }

    private func stopBlue() {
        for link in Array(links.values.joined()) where link.carrier == .bluetooth { link.close() }
        blue?.stop()
        blue = nil
        blueState = .off
    }

    func setBluetooth(_ on: Bool) {
        guard on != usesBluetooth else { return }
        usesBluetooth = on
        keep(on, "phoneBluetooth")
        guard isOn else { return }
        if on {
            startBlue()
            if pins.isEmpty, !isLooking { look() }
        } else {
            stopBlue()
        }
        tuneBeat()
    }

    private func stop() {
        for link in links.values.joined() { link.close(quietly: true) }
        links = [:]
        lan?.stop()
        lan = nil
        blue?.stop()
        blue = nil
        blueState = .off
        path?.cancel()
        path = nil
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        wake = nil
        beat?.invalidate()
        beat = nil
        for timer in pairTimers.values { timer.cancel() }
        pairTimers = [:]
        lookTimer?.cancel()
        announceSoon?.cancel()
        toastTimer?.cancel()
        isLooking = false
        isMuted = false
        mutedTries = 0
        ringerMuted = false
        devices = devices.filter(\.isPaired).map {
            var device = $0
            device.isLinked = false
            device.overBluetooth = false
            device.pairing = .none
            device.battery = nil
            device.signal = nil
            return device
        }
        book = PhoneBook()          // what the phone said is not kept past this
        calls.clear()
        icons = [:]
        resumeMusic()
        setToasts([])
    }

    /// Quitting: the phone is told at once rather than finding out a minute later.
    func shutDown() { if isOn { stop() } }

    /// This Mac's id, key and certificate: read, or made the first time.
    private func loadKeys() {
        guard let loaded = PhoneKeys.load(directory: directory) else { return }
        keys = loaded.keys
        if loaded.isNew, !pins.isEmpty {            // another key: no phone knows this Mac any more
            pins = [:]
            devices = []
            saveDevices()
        }
    }

    private func sync() {
        lan?.update(pins: pins, linked: Set(links.keys), open: isLooking)
        var homes: [String: String] = [:]
        for device in devices where device.isPaired { homes[device.id] = device.bluetooth }
        blue?.update(pins: pins, homes: homes, linked: Set(links.keys), open: isLooking)
    }

    // MARK: Here I am

    /// To everybody on the network, and straight to where paired phones were last seen (a sleeping phone may not
    /// hear what is said to everybody). `everyone`: also to phones that seem to be connected.
    func announce(everyone: Bool = false) {
        lan?.announce(to: devices.compactMap { $0.isPaired && (everyone || !$0.isLinked) ? $0.address : nil } + typed)
        blue?.dial(eager: everyone)          // it decides by itself how seldom that really happens
    }

    private func announceLater(_ seconds: TimeInterval, everyone: Bool = false) {
        announceSoon?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.announce(everyone: everyone) }
        announceSoon = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    /// Once a minute, and only while there is somebody to find: a paired phone that is away, or a new one.
    private func tuneBeat() {
        let wanted = (lan != nil || blue != nil) && (isLooking || devices.contains { $0.isPaired && !$0.isLinked })
        // While somebody is setting a phone up (ten minutes at most) it is said every few seconds, so that the phone
        // shows up the moment macOS lets ATFM onto the network.
        let every = Self.scratch ? 2 : (isLooking && found.isEmpty ? 5 : Self.beatEvery)
        if wanted, beat == nil || beat?.timeInterval != every {
            beat?.invalidate()
            let timer = Timer(timeInterval: every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.announce() } }
            timer.tolerance = every * 0.2
            RunLoop.main.add(timer, forMode: .common)
            beat = timer
        } else if !wanted {
            beat?.invalidate()
            beat = nil
        }
    }

    /// Lets devices nobody has paired with answer, for ten minutes.
    func look() {
        guard lan != nil || blue != nil else { return }
        isLooking = true
        trouble = nil
        lookTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.stopLooking() }
        lookTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lookFor, execute: item)
        sync()
        announce(everyone: true)
        tuneBeat()
    }

    func stopLooking() {
        lookTimer?.cancel()
        guard isLooking else { return }
        isLooking = false
        for device in found {
            for link in links[device.id] ?? [] { link.close(quietly: true) }
            links[device.id] = nil
            dropPairing(device.id)
        }
        devices.removeAll { !$0.isPaired }
        sync()
        tuneBeat()
    }

    /// A phone that does not find the Mac by itself is told directly. false: not an address on a network like this.
    @discardableResult
    func reach(_ address: String) -> Bool {
        let address = address.trimmingCharacters(in: .whitespaces)
        guard PhoneSocket.isPrivate(address), !address.hasPrefix("127.") else { return false }
        if !typed.contains(address) { typed.append(address) }
        announce()
        return true
    }

    // MARK: Connections

    private func index(_ id: String) -> Int? { devices.firstIndex { $0.id == id } }

    private func linked(_ link: PhoneLink) {
        let id = link.who.id
        guard isOn, pins[id] != nil || isLooking, pins[id] == nil || pins[id] == link.certificate else { return link.close(quietly: true) }
        if pins[id] == nil, index(id) == nil, found.count >= Self.mostFound { return link.close(quietly: true) }
        let first = links[id]?.isEmpty ?? true
        links[id, default: []].append(link)
        link.onPacket = { [weak self, weak link] packet in
            if let link { self?.got(packet, from: link) }
        }
        link.onClose = { [weak self, weak link] in
            if let link { self?.lost(link) }
        }
        if index(id) == nil {
            devices.append(PhoneDevice(id: id, name: link.who.name.isEmpty ? "폰" : link.who.name, type: link.who.type, isPaired: false))
        }
        if let index = index(id) {
            if !link.who.name.isEmpty { devices[index].name = link.who.name }
            devices[index].type = link.who.type
            devices[index].isLinked = true
            devices[index].overBluetooth = links[id]?.allSatisfy { $0.carrier == .bluetooth } ?? false
            if link.carrier == .lan {
                devices[index].address = link.address
            } else if pins[id] != nil, devices[index].bluetooth == nil {
                devices[index].bluetooth = link.address
            }
        }
        link.start()
        sync()
        tuneBeat()
        trace?("linked \(link.who.name) paired=\(pins[id] != nil) links=\(links[id]?.count ?? 0)")
        if pins[id] != nil {
            if first { book.forget(device: id) }
            greet(link)
            saveDevices()
        }
    }

    private func lost(_ link: PhoneLink) {
        let id = link.who.id
        links[id]?.removeAll { $0 === link }
        guard links[id]?.isEmpty ?? true else {
            if let index = index(id) { devices[index].overBluetooth = links[id]?.allSatisfy { $0.carrier == .bluetooth } ?? false }
            // Two connections were made at once and the phone kept this one: what was said on the other may not have arrived.
            if pins[id] != nil, let rest = best(id) { greet(rest) }
            return
        }
        links[id] = nil
        dropPairing(id)
        if let index = index(id) {
            if devices[index].isPaired {
                devices[index].isLinked = false
                devices[index].overBluetooth = false
                devices[index].signal = nil
            } else {
                devices.remove(at: index)
            }
        }
        if calls.current?.device == id {
            calls.clear()
            ringerMuted = false
            dropToast("call")
            resumeMusic()
        }
        sync()
        tuneBeat()
        trace?("lost \(link.who.name)")
    }

    /// A paired phone came with another certificate: somebody else under its name, or the phone was set up anew.
    private func refused(_ id: String, bluetooth: PhoneBlue.Refusal? = nil) {
        guard let device = devices.first(where: { $0.id == id }) else { return }
        if bluetooth == .address {
            trouble = "\u{201C}\(device.name)\u{201D} 이름으로 연결하려는 기기가 처음 연결했던 것과 다른 블루투스 기기라서 연결하지 않았어요. 폰을 바꿨다면 오른쪽 위 메뉴에서 페어링을 지우고 다시 연결해 주세요."
        } else {
            trouble = "\(device.name)의 인증서가 기억해 둔 것과 달라서 연결하지 않았어요. 폰 앱을 새로 깔았다면 오른쪽 위 메뉴에서 페어링을 지우고 다시 연결해 주세요."
        }
        trace?("refused \(device.name)\(bluetooth == .address ? " (another bluetooth address)" : "")")
    }

    /// The connection things are said on: the network when there is one (the phone listens there first), else Bluetooth.
    private func best(_ id: String) -> PhoneLink? { links[id]?.last { $0.carrier == .lan } ?? links[id]?.last }

    private func send(_ id: String, _ packet: PhonePacket) { best(id)?.send(packet) }

    /// The first words to a paired phone: "what is on your screen?", and what it can ask this Mac to do.
    private func greet(_ link: PhoneLink) {
        link.send(PhonePacket(PhonePacket.notificationRequest, ["request": true]))
        link.send(commandList)
    }

    private var commandList: PhonePacket {
        let list: [String: Any] = ["alarm": ["name": "알람이 울려요 (ATFM에 알리기)", "command": "ATFM"]]
        let text = (try? JSONSerialization.data(withJSONObject: list)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return PhonePacket(PhonePacket.commands, ["commandList": text, "canAddCommand": false])
    }

    // MARK: What the phone says

    private func got(_ packet: PhonePacket, from link: PhoneLink) {
        let id = link.who.id
        if packet.type == PhonePacket.pair { return pairing(packet, link) }
        // Over Bluetooth a file comes down the same connection: one that nobody takes is let through and dropped.
        var file = packet.payloadChannel
        defer { if let file { (link as? PhoneBlueLink)?.skip(file) } }
        guard pins[id] != nil else { return }           // before pairing, nothing else is listened to
        switch packet.type {
        case PhonePacket.notification: if notice(packet, link) { file = nil }
        case PhonePacket.telephony: telephony(packet, id)
        case PhonePacket.battery:
            if let index = index(id), let battery = PhoneBattery(packet: packet) { devices[index].battery = battery }
        case PhonePacket.signal:
            if let index = index(id) { devices[index].signal = PhoneSignal(packet: packet) }
        case PhonePacket.ping:
            say("ping", symbol: "dot.radiowaves.left.and.right", title: link.who.name, text: packet.string("message") ?? "핑!")
        case PhonePacket.commandRequest:
            if packet.bool("requestCommandList") { link.send(commandList) } else if let key = packet.string("key") { command(key, id) }
        default: break
        }
    }

    /// true: the picture that came with it is being taken.
    private func notice(_ packet: PhonePacket, _ link: PhoneLink) -> Bool {
        let change = book.take(packet, device: link.who.id)
        trace?("notice \(change)")
        switch change {
        case .nothing: return false
        case .removed(let id):
            dropToast("notice." + id)
            return false
        case .shown(let id, let shows):
            let takes = fetchIcon(packet, link)
            if shows, pops, canShow, let notice = book.notice(id), !quietApps.contains(notice.app) {
                toast(PhoneToast(id: "notice." + id, kind: .notice(id), until: Date().addingTimeInterval(Self.noticeStays)))
            }
            return takes
        }
    }

    /// The picture that comes with a notification — fetched once per picture and kept in memory only.
    /// Over the network it waits at a port of the phone; over Bluetooth it comes down a stream of the connection.
    private func fetchIcon(_ packet: PhonePacket, _ link: PhoneLink) -> Bool {
        guard let hash = packet.string("payloadHash"), icons[hash] == nil, let size = packet.payloadSize else { return false }
        let done: (Data?) -> Void = { [weak self] data in
            MainActor.assumeIsolated {
                guard let self, let data, Insecure.MD5.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash, let image = NSImage(data: data) else { return }
                if self.icons.count > 300 { self.icons = [:] }
                self.icons[hash] = image
                self.iconCount += 1
                self.trace?("icon \(data.count) bytes")
            }
        }
        if let link = link as? PhoneBlueLink {
            guard let stream = packet.payloadChannel, size <= PhoneLan.payloadLimit else { return false }
            link.fetch(stream, size: size, done: done)
            return true
        }
        guard let port = packet.payloadPort, let lan else { return false }
        lan.fetch(from: link.address, port: port, size: size, certificate: link.certificate, done: done)
        return true
    }

    private func telephony(_ packet: PhonePacket, _ id: String) {
        let change = calls.take(packet, device: id)
        trace?("call \(change)")
        switch change {
        case .nothing: break
        case .rang:
            ringerMuted = false
            if callPops, canShow { toast(PhoneToast(id: "call", kind: .call, until: nil)) }
            if pausesMusic, !pausedMusic, musicIsPlaying() {
                toggleMusic()
                pausedMusic = true
            }
        case .answered:
            if callPops, canShow, !toasts.contains(where: { $0.id == "call" }) { toast(PhoneToast(id: "call", kind: .call, until: nil)) }
        case .ended:
            ringerMuted = false
            dropToast("call")
            resumeMusic()
        case .missed:
            ringerMuted = false
            if callPops, canShow { toast(PhoneToast(id: "call", kind: .call, until: Date().addingTimeInterval(8))) } else { calls.clear() }
            resumeMusic()
        }
    }

    private func resumeMusic() {
        guard pausedMusic else { return }
        pausedMusic = false
        if !musicIsPlaying() { toggleMusic() }
    }

    /// The phone asks this Mac to do one of the things it was told it can ask for.
    private func command(_ key: String, _ id: String) {
        guard key == "alarm", Date().timeIntervalSince(lastSignal) > 5 else { return }
        lastSignal = Date()
        let name = devices.first { $0.id == id }?.name ?? "폰"
        book.add(PhoneNotice(id: PhoneBook.id(device: id, key: "atfm.alarm"), device: id, key: "atfm.alarm", app: "시계", title: "폰 알람", text: "\(name)에서 알람이 울리고 있어요",
                             time: Date(), isLocal: true))
        trace?("alarm")
        if canShow { say("alarm", symbol: "alarm.fill", title: "폰 알람", text: "\(name)에서 알람이 울리고 있어요", seconds: 12) }
    }

    /// Nothing comes up over a locked screen.
    private var canShow: Bool { Self.scratch || !StatusTicker.screenIsLocked }

    // MARK: Pairing

    private func code(_ link: PhoneLink, _ stamp: Int) -> String {
        guard let keys, let theirs = DER.publicKeyInfo(ofCertificate: link.certificate) else { return "" }
        return PhoneKeys.verificationKey(keys.publicKeyInfo, theirs, timestamp: link.who.version >= 8 ? stamp : nil)
    }

    private func pairing(_ packet: PhonePacket, _ link: PhoneLink) {
        let id = link.who.id
        guard let index = index(id) else { return }
        let device = devices[index]
        guard packet.bool("pair") else {                // "no", or "not any more"
            dropPairing(id)
            if device.isPaired {
                forget(id)
                say("unpaired", symbol: "smartphone", title: device.name, text: "폰에서 페어링을 풀었어요")
            } else if case .asked = device.pairing {
                trouble = "폰에서 페어링을 받지 않았어요"
            }
            return
        }
        switch device.pairing {
        case .asked:                                    // the answer to what this Mac asked
            dropPairing(id)
            trust(link)
        case .asking: break                             // said twice
        case .none:
            if device.isPaired { forget(id, keepsLink: true) }      // the phone has forgotten this Mac and asks again
            let now = Int(Date().timeIntervalSince1970)
            let stamp = packet.int("timestamp")
            if link.who.version >= 8 {
                guard let stamp, abs(stamp - now) <= 1_800 else {
                    trouble = "폰과 맥의 시계가 30분 넘게 달라서 페어링할 수 없어요"
                    return
                }
            }
            guard let index = self.index(id) else { return }
            stamps[id] = stamp ?? now
            devices[index].pairing = .asking(code: code(link, stamp ?? now))
            toast(PhoneToast(id: "pair." + id, kind: .pairing(id), until: nil))
            pairTimer(id, 25) { $0.trace?("pair request ran out") }
            trace?("asked by \(device.name) code=\(code(link, stamp ?? now))")
        }
    }

    private func pairTimer(_ id: String, _ seconds: TimeInterval, _ then: @escaping (PhoneCenter) -> Void) {
        pairTimers[id]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pairTimers[id] = nil
            self.dropPairing(id)
            then(self)
        }
        pairTimers[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (Self.scratch ? min(seconds, 6) : seconds), execute: item)
    }

    private func dropPairing(_ id: String) {
        pairTimers[id]?.cancel()
        pairTimers[id] = nil
        stamps[id] = nil
        if let index = index(id) { devices[index].pairing = .none }
        dropToast("pair." + id)
    }

    /// Asks the phone; it shows a notification with "Accept".
    func pair(_ id: String) {
        guard let index = index(id), let link = best(id), !devices[index].isPaired, devices[index].pairing == .none else { return }
        let stamp = Int(Date().timeIntervalSince1970)
        stamps[id] = stamp
        trouble = nil
        devices[index].pairing = .asked(code: code(link, stamp))
        link.send(PhonePacket(PhonePacket.pair, ["pair": true, "timestamp": stamp]))
        trace?("asking \(devices[index].name) code=\(code(link, stamp))")
        pairTimer(id, 30) { $0.trouble = "폰에서 답이 없었어요. 폰에 뜬 KDE Connect 알림에서 수락을 눌러 주세요." }
    }

    func accept(_ id: String) {
        guard let index = index(id), case .asking = devices[index].pairing, let link = best(id) else { return }
        dropPairing(id)
        link.send(PhonePacket(PhonePacket.pair, ["pair": true]))
        trust(link)
    }

    /// "No" to the phone's request, or taking back this Mac's own.
    func reject(_ id: String) {
        guard let index = index(id), devices[index].pairing != .none else { return }
        dropPairing(id)
        send(id, PhonePacket(PhonePacket.pair, ["pair": false]))
    }

    private func trust(_ link: PhoneLink) {
        let id = link.who.id
        guard let index = index(id) else { return }
        pins[id] = link.certificate
        devices[index].isPaired = true
        devices[index].pairing = .none
        devices[index].bluetooth = links[id]?.first { $0.carrier == .bluetooth }?.address
        trouble = nil
        saveDevices()
        sync()
        tuneBeat()
        greet(link)
        trace?("paired with \(devices[index].name)")
        say("paired", symbol: "checkmark.circle.fill", title: devices[index].name, text: "연결됐어요. 이제 폰의 알림과 전화가 여기로 와요.")
    }

    func unpair(_ id: String) {
        send(id, PhonePacket(PhonePacket.pair, ["pair": false]))
        forget(id)
    }

    private func forget(_ id: String, keepsLink: Bool = false) {
        pins[id] = nil
        book.forgetAll(device: id)
        if calls.current?.device == id {
            calls.clear()
            dropToast("call")
        }
        for toast in toasts { if case .notice(let notice) = toast.kind, notice.hasPrefix(id + "\u{1}") { dropToast(toast.id) } }
        if let index = index(id) {
            devices[index].isPaired = false
            devices[index].bluetooth = nil
            devices[index].battery = nil
            devices[index].signal = nil
            if !keepsLink, !isLooking {
                for link in links[id] ?? [] { link.close(quietly: true) }
                links[id] = nil
                devices.remove(at: index)
            }
        }
        saveDevices()
        sync()
        tuneBeat()
    }

    // MARK: What can be done about a notification, a call, the phone

    func reply(_ id: String, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let notice = book.notice(id), let replyID = notice.replyID, !text.isEmpty else { return }
        send(notice.device, PhonePacket(PhonePacket.notificationReply, ["requestReplyId": replyID, "message": text]))
        dropToast("notice." + id)
    }

    /// Takes it off the phone as well.
    func dismiss(_ id: String) {
        guard let notice = book.notice(id) else { return }
        if !notice.isLocal { send(notice.device, PhonePacket(PhonePacket.notificationRequest, ["cancel": notice.key])) }
        book.remove(id)
        dropToast("notice." + id)
    }

    func dismissAll() {
        for notice in book.notices where notice.isLocal || notice.isClearable { dismiss(notice.id) }
    }

    /// Presses one of the notification's own buttons on the phone.
    func act(_ id: String, _ action: String) {
        guard let notice = book.notice(id), notice.actions.contains(action) else { return }
        send(notice.device, PhonePacket(PhonePacket.notificationAction, ["key": notice.key, "action": action]))
    }

    /// The phone stops ringing; the call itself goes on until it is answered there or the caller gives up.
    func muteRinger() {
        guard let call = calls.current, call.state == .ringing else { return }
        send(call.device, PhonePacket(PhonePacket.muteRinger))
        ringerMuted = true
    }

    /// The phone rings at full volume until somebody picks it up.
    func ring(_ id: String) { send(id, PhonePacket(PhonePacket.findPhone)) }

    func ping(_ id: String) { send(id, PhonePacket(PhonePacket.ping, ["message": "ATFM에서 보낸 핑"])) }

    /// Looks for the phone again and asks it what is on its screen.
    func refresh() {
        announce(everyone: true)
        for device in paired where device.isLinked { send(device.id, PhonePacket(PhonePacket.notificationRequest, ["request": true])) }
    }

    // MARK: Cards

    private func setToasts(_ next: [PhoneToast]) {
        toasts = next
        toastTimer?.cancel()
        if let soonest = toasts.compactMap(\.until).min() {
            let item = DispatchWorkItem { [weak self] in self?.expire() }
            toastTimer = item
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, soonest.timeIntervalSinceNow), execute: item)
        }
        toastsChanged?()
    }

    private func toast(_ toast: PhoneToast) {
        var next = toasts.filter { $0.id != toast.id }
        next.insert(toast, at: 0)
        while next.count > 4, let last = next.lastIndex(where: { $0.until != nil }) { next.remove(at: last) }
        setToasts(next)
    }

    private func say(_ id: String, symbol: String, title: String, text: String, seconds: TimeInterval = 6) {
        guard canShow else { return }
        toast(PhoneToast(id: id, kind: .word(symbol: symbol, title: title, text: text), until: Date().addingTimeInterval(seconds)))
    }

    private func expire() {
        let now = Date()
        if toasts.contains(where: { $0.id == "call" && ($0.until ?? .distantFuture) <= now }), calls.current?.state == .missed { calls.clear() }
        setToasts(toasts.filter { ($0.until ?? .distantFuture) > now })
    }

    func dropToast(_ id: String) {
        guard toasts.contains(where: { $0.id == id }) else { return }
        if id == "call", calls.current?.state == .missed { calls.clear() }
        setToasts(toasts.filter { $0.id != id })
    }

    /// A card somebody is typing into stays.
    func hold(_ id: String, _ on: Bool) {
        guard let index = toasts.firstIndex(where: { $0.id == id }) else { return }
        var next = toasts
        next[index].until = on ? nil : Date().addingTimeInterval(4)
        setToasts(next)
        if on { keyboardWanted?() }
    }

    /// What a card may say right now.
    var cardsHideText: Bool { hidesText || hidesNow() }

    // MARK: Kept on disk: who is paired (never what a phone said)

    private struct Kept: Codable {
        var id: String
        var name: String
        var type: String
        var certificate: String
        var address: String?
        var bluetooth: String?
    }

    private var devicesFile: URL { directory.appendingPathComponent("devices.json") }

    private func loadDevices() {
        guard let data = try? Data(contentsOf: devicesFile), let kept = try? JSONDecoder().decode([Kept].self, from: data) else { return }
        for item in kept {
            guard PhoneWho.isValid(id: item.id), let certificate = Data(base64Encoded: item.certificate) else { continue }
            pins[item.id] = certificate
            devices.append(PhoneDevice(id: item.id, name: item.name, type: item.type, isPaired: true, address: item.address, bluetooth: item.bluetooth))
        }
    }

    private func saveDevices() {
        let kept = devices.compactMap { device in pins[device.id].map { Kept(id: device.id, name: device.name, type: device.type, certificate: $0.base64EncodedString(), address: device.address, bluetooth: device.bluetooth) } }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(kept) {
            try? data.write(to: devicesFile, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: devicesFile.path)
        }
    }

    // MARK: Debug (scratch data only)

    /// A made-up phone with made-up notifications, for pictures of the tab and the cards.
    func debugFill(_ words: Set<String>) {
        guard Self.scratch else { return }
        let id = "0123456789abcdef0123456789abcdef"
        isOn = true
        if words.contains("setup") {
            isLooking = true
            devices = [PhoneDevice(id: id, name: "하늘의 Galaxy", type: "phone", isPaired: false, isLinked: true, address: "192.168.0.24",
                                   pairing: words.contains("asked") ? .asked(code: "4F2A9C1E") : .none)]
            if words.contains("blue") {
                usesBluetooth = true
                blueState = .on
            }
            return
        }
        devices = [PhoneDevice(id: id, name: "하늘의 Galaxy", type: "phone", isPaired: true, isLinked: !words.contains("away"), address: "192.168.0.24",
                               battery: PhoneBattery(charge: 78, isCharging: true, isLow: false), signal: PhoneSignal(kind: "5G", bars: 3))]
        let now = Date()
        func notice(_ key: String, _ app: String, _ title: String, _ text: String, _ ago: TimeInterval, reply: Bool = false, actions: [String] = []) {
            var one = PhoneNotice(id: PhoneBook.id(device: id, key: key), device: id, key: key, app: app, title: title, text: text, time: now.addingTimeInterval(-ago))
            one.replyID = reply ? "reply-" + key : nil
            one.actions = actions
            book.add(one)
        }
        notice("k1", "카카오톡", "김하늘", "내일 발표 자료 몇 시까지 보내면 돼?", 40, reply: true, actions: ["읽음"])
        notice("k2", "메시지", "한빛택배", "[Web발신] 고객님의 상품이 오늘 14~16시에 배송될 예정입니다.", 780, reply: true)
        notice("k3", "Gmail", "한빛고등학교 도서관", "예약하신 책이 도착했습니다. 3일 안에 찾아가 주세요.", 3_900, actions: ["보관", "답장"])
        notice("k4", "시계", "곧 울릴 알람", "오전 7:00 · 평일", 5_400, actions: ["끄기"])
        if words.contains("call") { _ = calls.take(PhonePacket(PhonePacket.telephony, ["event": "ringing", "contactName": "김하늘", "phoneNumber": "010-0000-0000"]), device: id) }
        var cards: [PhoneToast] = []
        if words.contains("call") { cards.append(PhoneToast(id: "call", kind: .call, until: nil)) }
        if words.contains("pairing") {
            devices[0].pairing = .asking(code: "4F2A9C1E")
            cards.append(PhoneToast(id: "pair." + id, kind: .pairing(id), until: nil))
        }
        if words.contains("cards") {
            cards.append(PhoneToast(id: "notice." + PhoneBook.id(device: id, key: "k1"), kind: .notice(PhoneBook.id(device: id, key: "k1")), until: nil))
            cards.append(PhoneToast(id: "alarm", kind: .word(symbol: "alarm.fill", title: "폰 알람", text: "하늘의 Galaxy에서 알람이 울리고 있어요"), until: nil))
        }
        if words.contains("blue") {
            usesBluetooth = true
            blueState = words.contains("blueask") ? .asking : words.contains("bluedenied") ? .denied : .on
            if words.contains("bluelinked") {
                devices[0].bluetooth = "aa-bb-cc-00-00-01"
                devices[0].overBluetooth = true
            }
        }
        if words.contains("quiet") { quietApps = ["카카오톡"] }
        if words.contains("hide") { hidesText = true }
        if !cards.isEmpty { setToasts(cards) }
    }

    /// Steps separated by ";", against whatever is at the other end of ATFM_DEBUG_PHONE_NET (a made-up phone on
    /// this Mac): on, off, wait:<seconds>, look, pair, accept, reject, unpair, reply:<text>, dismiss, act:<name>,
    /// mute, ring, ping, refresh, state.
    func debugPlay(_ script: String) async {
        guard Self.scratch else { return }
        for step in script.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            let word = parts.first ?? "", value = parts.count > 1 ? parts[1] : ""
            trace?("step \(step)")
            switch word {
            case "on": setOn(true)
            case "off": setOn(false)
            case "wait": try? await Task.sleep(nanoseconds: UInt64((Double(value) ?? 1) * 1_000_000_000))
            case "look": look()
            case "pair": if let device = found.first { pair(device.id) }
            case "accept": if let device = devices.first(where: { if case .asking = $0.pairing { return true } else { return false } }) { accept(device.id) }
            case "reject": if let device = devices.first(where: { $0.pairing != .none }) { reject(device.id) }
            case "unpair": if let device = paired.first { unpair(device.id) }
            case "reply": if let notice = book.notices.first(where: \.canReply) { reply(notice.id, value) }
            case "dismiss": if let notice = book.notices.first { dismiss(notice.id) }
            case "act": if let notice = book.notices.first(where: { $0.actions.contains(value) }) { act(notice.id, value) }
            case "mute": muteRinger()
            case "ring": if let phone { ring(phone.id) }
            case "ping": if let phone { ping(phone.id) }
            case "refresh": refresh()
            case "blue": setBluetooth(value != "off")
            case "state":
                let people = devices.map { "\($0.name)[paired=\($0.isPaired) linked=\($0.isLinked) blue=\($0.overBluetooth) home=\($0.bluetooth ?? "-") battery=\($0.battery.map { String($0.charge) } ?? "-") signal=\($0.signal.map { "\($0.kind)/\($0.bars)" } ?? "-") pairing=\($0.pairing)]" }
                trace?("state on=\(isOn) looking=\(isLooking) devices=\(people) notices=\(book.notices.map { "\($0.app)|\($0.summary)|reply=\($0.canReply)|actions=\($0.actions)|icon=\($0.iconHash.map { icons[$0] != nil } ?? false)" }) call=\(calls.current.map { "\($0.state) \($0.who) \($0.number) muted=\(ringerMuted)" } ?? "-") toasts=\(toasts.map(\.id)) trouble=\(trouble ?? "-")")
            default: trace?("unknown step \(step)")
            }
        }
        trace?("done")
    }

    // MARK: This Mac

    static func macName() -> String {
        if scratch { return "ATFM 시험용 맥" }
        let name = PhoneWho.clean(name: (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "")
        return name.isEmpty ? "Mac" : name
    }

    static func macType() -> String {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [Any] else { return "desktop" }
        return list.isEmpty ? "desktop" : "laptop"
    }
}
