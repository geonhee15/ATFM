import Foundation

/// One line of the KDE Connect protocol: a type and a body — and, when a file comes with it, how long the file
/// is and the port to fetch it from. This is what the KDE Connect app on an Android phone speaks, so ATFM can be
/// talked to by a phone without an app of its own.
struct PhonePacket {
    var type: String
    var body: [String: Any]
    var payloadSize: Int?
    /// Where the file that comes with the packet is fetched: a port (over the network) …
    var payloadPort: Int?
    /// … or a stream of the connection itself (over Bluetooth).
    var payloadChannel: UUID?

    static let identity = "kdeconnect.identity"
    static let pair = "kdeconnect.pair"
    static let notification = "kdeconnect.notification"
    static let notificationRequest = "kdeconnect.notification.request"
    static let notificationReply = "kdeconnect.notification.reply"
    static let notificationAction = "kdeconnect.notification.action"
    static let telephony = "kdeconnect.telephony"
    static let muteRinger = "kdeconnect.telephony.request_mute"
    static let battery = "kdeconnect.battery"
    static let signal = "kdeconnect.connectivity_report"
    static let ping = "kdeconnect.ping"
    static let findPhone = "kdeconnect.findmyphone.request"
    static let commands = "kdeconnect.runcommand"
    static let commandRequest = "kdeconnect.runcommand.request"

    static let version = 8
    /// What ATFM takes. The phone sends nothing that is not named here, and switches a plugin on only when one of
    /// its packets is in one of the two lists.
    static let incoming = [notification, telephony, battery, signal, ping, commandRequest]
    static let outgoing = [notificationRequest, notificationReply, notificationAction, muteRinger, findPhone, ping, commands]

    init(_ type: String, _ body: [String: Any] = [:]) {
        self.type = type
        self.body = body
    }

    /// nil: not a packet.
    init?(line: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let type = object["type"] as? String else { return nil }
        self.type = type
        body = object["body"] as? [String: Any] ?? [:]
        payloadSize = (object["payloadSize"] as? NSNumber)?.intValue
        let info = object["payloadTransferInfo"] as? [String: Any]
        payloadPort = (info?["port"] as? NSNumber)?.intValue
        payloadChannel = (info?["uuid"] as? String).flatMap(UUID.init(uuidString:))
    }

    /// The packet as it goes over the wire, the line break included.
    var line: Data {
        let object: [String: Any] = ["id": Int64(Date().timeIntervalSince1970 * 1000), "type": type, "body": body]
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        data.append(10)
        return data
    }

    /// The same line in ASCII only, every other letter written as an escape (\uXXXX). Over Bluetooth the phone
    /// app reads the first line a byte at a time and takes each byte for a letter, so a name in Hangul would
    /// arrive as nonsense; escapes mean the same to every JSON reader.
    var asciiLine: Data {
        let line = self.line
        guard line.contains(where: { $0 >= 0x80 }), let text = String(data: line, encoding: .utf8) else { return line }
        var out = ""
        for unit in text.utf16 {
            if unit < 0x80 { out.unicodeScalars.append(Unicode.Scalar(UInt8(unit))) } else { out += String(format: "\\u%04x", unit) }
        }
        return Data(out.utf8)
    }

    func string(_ key: String) -> String? { body[key] as? String }

    /// The phone writes some flags as the word "true".
    func bool(_ key: String) -> Bool {
        if let text = body[key] as? String { return text == "true" }
        return (body[key] as? NSNumber)?.boolValue ?? false
    }

    func int(_ key: String) -> Int? {
        if let text = body[key] as? String { return Int(text) }
        return (body[key] as? NSNumber)?.intValue
    }
}

/// What a device says about itself.
struct PhoneWho: Equatable {
    var id: String
    var name: String
    var type: String
    var version: Int
    var tcpPort: Int?
    /// The device this was written for, when it says so (the line a device sends before the connection is encrypted).
    var target: String?
    var targetVersion: Int?

    init(id: String, name: String, type: String, version: Int = PhonePacket.version, tcpPort: Int? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.version = version
        self.tcpPort = tcpPort
    }

    init?(packet: PhonePacket) {
        guard packet.type == PhonePacket.identity, let id = packet.string("deviceId"), Self.isValid(id: id), let version = packet.int("protocolVersion") else { return nil }
        self.id = id
        name = Self.clean(name: packet.string("deviceName") ?? "")
        type = packet.string("deviceType") ?? "phone"
        self.version = version
        tcpPort = packet.int("tcpPort")
        target = packet.string("targetDeviceId")
        targetVersion = packet.int("targetProtocolVersion")
    }

    /// 32 to 38 letters, digits, "_" or "-".
    static func isValid(id: String) -> Bool {
        (32...38).contains(id.utf8.count) && id.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 || $0 == 45 }
    }

    /// A name without the marks the protocol does not allow in one, at most 32 characters long.
    static func clean(name: String) -> String {
        let banned = Set("\"',;:.!?()[]<>")
        return String(String(name.filter { !banned.contains($0) && !$0.isNewline }).trimmingCharacters(in: .whitespaces).prefix(32))
    }

    /// ATFM's own card. `tcpPort`: where it listens (announcements only); `target`: the device this line is for;
    /// `certificate`: the certificate as text (Bluetooth only, where there is no TLS to show it).
    static func packet(id: String, name: String, type: String, tcpPort: Int? = nil, target: PhoneWho? = nil, certificate: String? = nil) -> PhonePacket {
        var body: [String: Any] = ["deviceId": id, "deviceName": name, "deviceType": type, "protocolVersion": PhonePacket.version,
                                   "incomingCapabilities": PhonePacket.incoming, "outgoingCapabilities": PhonePacket.outgoing]
        if let tcpPort { body["tcpPort"] = tcpPort }
        if let certificate { body["certificate"] = certificate }
        if let target {
            body["targetDeviceId"] = target.id
            body["targetProtocolVersion"] = target.version
        }
        return PhonePacket(PhonePacket.identity, body)
    }
}

/// Lines out of a stream of bytes.
struct PhoneLines {
    private(set) var buffer = Data()
    /// More than this without a line break is not a packet any more.
    static let longest = 8 * 1024 * 1024

    init(_ start: Data = Data()) { buffer = start }

    mutating func add(_ data: Data) { buffer.append(data) }

    var isTooLong: Bool { buffer.count > Self.longest }

    mutating func next() -> Data? {
        guard let end = buffer.firstIndex(of: 10) else { return nil }
        let line = buffer.subdata(in: buffer.startIndex..<end)
        buffer = buffer.subdata(in: buffer.index(after: end)..<buffer.endIndex)
        return line
    }
}
