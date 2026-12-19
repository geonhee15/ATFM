import CoreBluetooth
import Foundation
import IOBluetooth

/// The Mac's Bluetooth, as far as the phone link needs it: a service the phone app can connect to (the one the
/// KDE Connect desktop app offers), and connections to the same service on the phone.
///
/// Only devices that are paired with this Mac in the system's Bluetooth settings are talked to, in either
/// direction, and nothing is ever searched for: no scan, only "is this paired device there?".
/// Everything here runs on the main queue. Nothing of it is touched in scratch runs.
final class PhoneRadio: NSObject, PhoneAir, CBCentralManagerDelegate {
    var onPipe: ((PhonePipe) -> Void)?
    var onNear: ((String) -> Void)?
    /// Only there to make macOS ask whether ATFM may use Bluetooth. It never scans.
    private var asker: CBCentralManager?
    private var record: IOBluetoothSDPServiceRecord?
    private var opens: IOBluetoothUserNotification?
    private var connects: IOBluetoothUserNotification?
    private var attempts: [String: PhoneRadioAttempt] = [:]
    private var arriving: [PhoneRadioPipe] = []

    static func bytes(_ id: UUID) -> Data { withUnsafeBytes(of: id.uuid) { Data($0) } }
    private static func short(_ value: UInt16) -> Data { Data([UInt8(value >> 8), UInt8(value & 0xff)]) }

    func start() -> PhoneBlueState {
        let asked = CBCentralManager.authorization
        if asked == .denied || asked == .restricted {
            asker = nil
            takeDown()
            return .denied
        }
        if asked == .notDetermined {
            if asker == nil { asker = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false]) }
            return .asking
        }
        asker = nil
        guard let controller = IOBluetoothHostController.default(), controller.powerState == kBluetoothHCIPowerStateON else {
            takeDown()
            return .noPower
        }
        if record == nil { publish() }
        if connects == nil { connects = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:))) }
        return .on
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {}

    func stop() {
        asker = nil
        takeDown()
        for attempt in attempts.values { attempt.end(nil) }
        attempts = [:]
        for pipe in arriving { pipe.close() }
        arriving = []
    }

    private func takeDown() {
        opens?.unregister()
        opens = nil
        connects?.unregister()
        connects = nil
        record?.remove()
        record = nil
    }

    /// The service, described the way the KDE Connect desktop app describes it: the phone app looks for this
    /// name among the services of the devices it is paired with, and connects to the channel it finds there.
    private func publish() {
        let serial = Self.short(0x1101)
        let service: [String: Any] = [
            "0001 - ServiceClassIDList": [Self.bytes(PhoneBlue.service), serial],
            "0004 - ProtocolDescriptorList": [
                [Self.short(0x0100)],
                [Self.short(0x0003), ["DataElementType": 1, "DataElementSize": 1, "DataElementValue": 1] as [String: Any]] as [Any],     // the system picks a free channel
            ],
            "0005 - BrowseGroupList": [Self.short(0x1002)],
            "0009 - BluetoothProfileDescriptorList": [[serial, ["DataElementType": 1, "DataElementSize": 2, "DataElementValue": 0x0100] as [String: Any]] as [Any]],
            "0100 - ServiceName": "KDE Connect",
        ]
        guard let made = IOBluetoothSDPServiceRecord.publishedServiceRecord(with: service) else { return }
        var channel: BluetoothRFCOMMChannelID = 0
        guard made.getRFCOMMChannelID(&channel) == kIOReturnSuccess else {
            made.remove()
            return
        }
        record = made
        opens = IOBluetoothRFCOMMChannel.register(forChannelOpenNotifications: self, selector: #selector(opened(_:channel:)), withChannelID: channel,
                                                  direction: kIOBluetoothUserNotificationChannelDirectionIncoming)
    }

    @objc private func opened(_ note: IOBluetoothUserNotification, channel: IOBluetoothRFCOMMChannel) {
        guard channel.isIncoming(), let device = channel.getDevice(), device.isPaired(), let address = device.addressString else {
            channel.close()
            return
        }
        let pipe = PhoneRadioPipe(peer: address.lowercased())
        pipe.attach(channel)
        arriving.append(pipe)
        pipe.whenOpen(within: 15) { [weak self, weak pipe] isOpen in
            guard let self, let pipe else { return }
            self.arriving.removeAll { $0 === pipe }
            if isOpen, let take = self.onPipe { take(pipe) } else { pipe.close() }
        }
    }

    @objc private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard device.isPaired(), let address = device.addressString else { return }
        onNear?(address.lowercased())
    }

    /// Paired devices, without the kinds that cannot be a phone or a computer (the phone app leaves out the same).
    func candidates() -> [String] {
        let never = [kBluetoothDeviceClassMajorAudio, kBluetoothDeviceClassMajorPeripheral, kBluetoothDeviceClassMajorImaging, kBluetoothDeviceClassMajorWearable,
                     kBluetoothDeviceClassMajorToy, kBluetoothDeviceClassMajorHealth]
        return (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).compactMap { device in
            never.contains(Int(device.deviceClassMajor)) ? nil : device.addressString?.lowercased()
        }
    }

    func dial(_ address: String, done: @escaping (PhonePipe?) -> Void) {
        guard attempts[address] == nil, let device = IOBluetoothDevice(addressString: address), device.isPaired() else { return done(nil) }
        let attempt = PhoneRadioAttempt(device: device, address: address) { [weak self] pipe in
            self?.attempts[address] = nil
            done(pipe)
        }
        attempts[address] = attempt
        attempt.begin()
    }
}

/// One try at reaching the phone's KDE Connect service: ask the phone which channel it is on, then open it.
final class PhoneRadioAttempt: NSObject {
    private let device: IOBluetoothDevice
    private let address: String
    private var done: ((PhonePipe?) -> Void)?
    private var pipe: PhoneRadioPipe?
    private var timer: DispatchWorkItem?

    init(device: IOBluetoothDevice, address: String, done: @escaping (PhonePipe?) -> Void) {
        self.device = device
        self.address = address
        self.done = done
    }

    func begin() {
        let timer = DispatchWorkItem { [weak self] in self?.end(nil) }
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timer)
        // Asked every time: the phone app gives its service another channel whenever it starts listening anew.
        if device.performSDPQuery(self) != kIOReturnSuccess { end(nil) }
    }

    func end(_ result: PhoneRadioPipe?) {
        guard let done else { return }
        self.done = nil
        timer?.cancel()
        if result == nil { pipe?.close() }
        pipe = nil
        done(result)
    }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.sdpQueryComplete(device, status: status) }
            return
        }
        guard done != nil, pipe == nil else { return }
        var number: BluetoothRFCOMMChannelID = 0
        guard status == kIOReturnSuccess, let device, let record = Self.service(of: device), record.getRFCOMMChannelID(&number) == kIOReturnSuccess else { return end(nil) }
        let pipe = PhoneRadioPipe(peer: address)
        var channel: IOBluetoothRFCOMMChannel?
        guard device.openRFCOMMChannelAsync(&channel, withChannelID: number, delegate: pipe) == kIOReturnSuccess, let channel else { return end(nil) }
        pipe.attach(channel)
        self.pipe = pipe
        pipe.whenOpen(within: 20) { [weak self, weak pipe] isOpen in self?.end(isOpen ? pipe : nil) }
    }

    private static func service(of device: IOBluetoothDevice) -> IOBluetoothSDPServiceRecord? {
        let id = PhoneRadio.bytes(PhoneBlue.service)
        // Some versions of Android list a service with the bytes of its name turned around.
        for bytes in [id, Data(id.reversed())] {
            if let record = device.getServiceRecord(for: IOBluetoothSDPUUID(data: bytes)) { return record }
        }
        return (device.services as? [IOBluetoothSDPServiceRecord])?.first { $0.getServiceName() == "KDE Connect" }
    }
}

/// One Bluetooth serial channel.
final class PhoneRadioPipe: NSObject, PhonePipe, IOBluetoothRFCOMMChannelDelegate {
    static let mostWaiting = 2 << 20

    let peer: String
    /// What arrives before anybody listens is kept: the phone's first words may come while the channel is still
    /// being handed over.
    var onData: ((Data) -> Void)? {
        didSet {
            guard let onData, !early.isEmpty else { return }
            let data = early
            early = Data()
            onData(data)
        }
    }
    var onClose: (() -> Void)?
    private var channel: IOBluetoothRFCOMMChannel?
    private var isOpen = false
    private var isOver = false
    private var opened: ((Bool) -> Void)?
    private var early = Data()
    private var waiting = Data()
    private var sending: UnsafeMutableRawPointer?

    init(peer: String) {
        self.peer = peer
    }

    deinit {
        sending?.deallocate()
        if !isOver, let channel {
            channel.setDelegate(nil)
            channel.close()
        }
    }

    func attach(_ channel: IOBluetoothRFCOMMChannel) {
        self.channel = channel
        channel.setDelegate(self)
    }

    /// Tells once whether the channel has come up. A channel the other side opened may already be up when it is
    /// handed over, without another word about it: that is looked at after a second.
    func whenOpen(within seconds: TimeInterval, _ done: @escaping (Bool) -> Void) {
        opened = done
        if channel?.isIncoming() == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.opened != nil, self.channel?.isOpen() == true else { return }
                self.resolve(true)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.resolve(false) }
    }

    private func resolve(_ isUp: Bool) {
        guard let done = opened else { return }
        opened = nil
        isOpen = isUp && !isOver
        done(isOpen)
        if isOpen { pump() }
    }

    func write(_ data: Data) {
        guard !isOver else { return }
        waiting.append(data)
        if waiting.count > Self.mostWaiting { return finish() }
        pump()
    }

    /// One piece at a time, none bigger than the channel takes; the next goes when this one is on its way.
    private func pump() {
        guard isOpen, !isOver, sending == nil, !waiting.isEmpty, let channel else { return }
        let most = Int(channel.getMTU())
        let count = min(waiting.count, most > 0 ? min(most, 4096) : 127)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 1)
        waiting.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: count)
        waiting = Data(waiting.dropFirst(count))
        sending = buffer
        if channel.writeAsync(buffer, length: UInt16(count), refcon: nil) != kIOReturnSuccess { finish() }
    }

    func close() {
        guard !isOver else { return }
        isOver = true
        onClose = nil
        onData = nil
        opened = nil
        channel?.setDelegate(nil)
        channel?.close()
        channel = nil
    }

    /// The other side, or the radio, ended it.
    private func finish() {
        guard !isOver else { return }
        let done = onClose
        let waiter = opened
        close()
        waiter?(false)
        done?()
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    // MARK: IOBluetoothRFCOMMChannelDelegate

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        onMain { if error == kIOReturnSuccess { self.resolve(true) } else { self.finish() } }
    }

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard let dataPointer, dataLength > 0 else { return }
        let data = Data(bytes: dataPointer, count: dataLength)
        onMain {
            guard !self.isOver else { return }
            if let take = self.onData { take(data) } else if self.early.count < 1 << 16 { self.early.append(data) }
        }
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        onMain { self.finish() }
    }

    func rfcommChannelWriteComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status error: IOReturn) {
        onMain {
            self.sending?.deallocate()
            self.sending = nil
            if error == kIOReturnSuccess { self.pump() } else { self.finish() }
        }
    }
}

// MARK: - Scratch runs

/// Scratch runs only: connections on this Mac's own address stand in for Bluetooth, so that everything above the
/// radio can be tried against a made-up phone without Bluetooth being touched.
/// `ATFM_DEBUG_PHONE_BLUE=<port to listen on>,<port to call>[,<the Bluetooth address the other end is said to have>]`
final class PhoneLoop: PhoneAir {
    var onPipe: ((PhonePipe) -> Void)?
    var onNear: ((String) -> Void)?
    private let listenPort: UInt16
    private let dialPort: UInt16
    private let address: String
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?

    init?(_ spec: String?) {
        guard let parts = spec?.split(separator: ",").map(String.init), parts.count >= 2, let listen = UInt16(parts[0]), let dial = UInt16(parts[1]) else { return nil }
        listenPort = listen
        dialPort = dial
        address = parts.count > 2 ? parts[2] : "aa-bb-cc-00-00-01"
    }

    deinit { stop() }

    func start() -> PhoneBlueState {
        guard listener < 0, listenPort > 0 else { return .on }
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return .noPower }
        PhoneSocket.option(socket, SOL_SOCKET, SO_REUSEADDR, 1)
        guard PhoneSocket.bind(socket, "127.0.0.1", listenPort), listen(socket, 4) == 0 else {
            Darwin.close(socket)
            return .noPower
        }
        PhoneSocket.setBlocking(socket, false)
        listener = socket
        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: .main)
        source.setEventHandler { [weak self] in
            while true {
                let made = accept(socket, nil, nil)
                guard made >= 0 else { return }
                guard let self, let take = self.onPipe else {
                    Darwin.close(made)
                    continue
                }
                take(PhoneLoopPipe(socket: made, peer: self.address))
            }
        }
        source.setCancelHandler { Darwin.close(socket) }
        source.resume()
        self.source = source
        return .on
    }

    func stop() {
        source?.cancel()
        source = nil
        listener = -1
    }

    func candidates() -> [String] { dialPort > 0 ? [address] : [] }

    func dial(_ address: String, done: @escaping (PhonePipe?) -> Void) {
        let port = dialPort
        guard port > 0 else { return done(nil) }
        DispatchQueue.global(qos: .utility).async {
            let socket = PhoneSocket.connect("127.0.0.1", port, timeout: 2)
            DispatchQueue.main.async { done(socket.map { PhoneLoopPipe(socket: $0, peer: address) }) }
        }
    }
}

final class PhoneLoopPipe: PhonePipe {
    let peer: String
    var onData: ((Data) -> Void)? {
        didSet {
            guard let onData, !early.isEmpty else { return }
            let data = early
            early = Data()
            onData(data)
        }
    }
    var onClose: (() -> Void)?
    private let socket: Int32
    private var source: DispatchSourceRead?
    private var early = Data()
    private var isOver = false

    init(socket: Int32, peer: String) {
        self.socket = socket
        self.peer = peer
        PhoneSocket.tune(socket)
        PhoneSocket.setBlocking(socket, false)
        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: .main)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { Darwin.close(socket) }
        source.resume()
        self.source = source
    }

    deinit { source?.cancel() }

    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while !isOver {
            let count = read(socket, &buffer, buffer.count)
            if count > 0 {
                let data = Data(buffer[0..<count])
                if let take = onData { take(data) } else { early.append(data) }
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                let done = onClose
                close()
                done?()
                return
            } else if errno == EAGAIN {
                return
            }
        }
    }

    func write(_ data: Data) {
        guard !isOver else { return }
        if !PhoneSocket.writeAll(socket, data, timeout: 3) {
            let done = onClose
            close()
            done?()
        }
    }

    func close() {
        guard !isOver else { return }
        isOver = true
        onClose = nil
        onData = nil
        source?.cancel()
        source = nil
    }
}
