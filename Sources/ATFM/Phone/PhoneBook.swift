import Foundation

/// A notification on the phone, as it was told to this Mac.
struct PhoneNotice: Identifiable, Equatable {
    /// The device and the phone's own key for it.
    var id: String
    var device: String
    var key: String
    var app: String
    var title: String
    var text: String
    var time: Date
    var isClearable = true
    /// What the phone wants back with an answer typed here (a messenger that takes replies from the notification).
    var replyID: String?
    var actions: [String] = []
    var iconHash: String?
    /// Made by ATFM itself (the alarm signal): the phone knows nothing about it.
    var isLocal = false

    var canReply: Bool { replyID != nil }
    /// One line of it.
    var summary: String { title.isEmpty ? text : (text.isEmpty ? title : "\(title): \(text)") }
}

struct PhoneCall: Equatable {
    enum State { case ringing, talking, missed }
    var device: String
    var state: State
    var name: String
    var number: String
    var photo: Data?
    var since: Date

    /// Who it is, as far as the phone said.
    var who: String { !name.isEmpty ? name : (!number.isEmpty ? number : "모르는 번호") }
    /// The number, when it says more than the name does.
    var detail: String? { !name.isEmpty && !number.isEmpty && name != number ? number : nil }
}

struct PhoneBattery: Equatable {
    var charge: Int
    var isCharging: Bool
    var isLow: Bool
}

struct PhoneSignal: Equatable {
    var kind: String
    /// 0 to 4.
    var bars: Int
}

/// The phone's notifications as this Mac knows them — plain values, so the rules can be probed.
/// It mirrors the phone: what is dismissed there goes away here, and nothing is written to disk.
struct PhoneBook {
    private(set) var notices: [PhoneNotice] = []
    static let most = 150
    static let longestTitle = 200
    static let longestText = 2_000

    enum Change: Equatable {
        case nothing
        /// New, or changed. `pops`: it says something new and the phone did not mark it as old or as quiet.
        case shown(String, pops: Bool)
        case removed(String)
    }

    static func id(device: String, key: String) -> String { device + "\u{1}" + key }

    func notice(_ id: String) -> PhoneNotice? { notices.first { $0.id == id } }

    mutating func take(_ packet: PhonePacket, device: String, now: Date = Date()) -> Change {
        guard let key = packet.string("id"), !key.isEmpty else { return .nothing }
        let id = Self.id(device: device, key: key)
        if packet.bool("isCancel") { return remove(id) ? .removed(id) : .nothing }

        func tidy(_ key: String, _ limit: Int) -> String { String((packet.string(key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)) }
        let title = tidy("title", Self.longestTitle)
        var text = tidy("text", Self.longestText)
        if title.isEmpty, text.isEmpty { text = tidy("ticker", Self.longestText) }
        if title.isEmpty, text.isEmpty { text = "내용을 가린 알림" }            // the phone is set to keep this app's words to itself
        let app = tidy("appName", 60)
        let stamp = (packet.body["time"] as? String).flatMap(Double.init) ?? (packet.body["time"] as? NSNumber)?.doubleValue
        var notice = PhoneNotice(id: id, device: device, key: key, app: app.isEmpty ? "알림" : app, title: title, text: text,
                                 time: stamp.map { Date(timeIntervalSince1970: $0 / 1000) } ?? now)
        if notice.time > now.addingTimeInterval(60) { notice.time = now }     // a phone whose clock runs ahead
        notice.isClearable = packet.body["isClearable"] == nil || packet.bool("isClearable")
        notice.replyID = packet.string("requestReplyId").flatMap { $0.isEmpty ? nil : $0 }
        notice.actions = Array(((packet.body["actions"] as? [Any]) ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }.prefix(4))
        notice.iconHash = packet.string("payloadHash")
        let quiet = packet.bool("silent")

        if let index = notices.firstIndex(where: { $0.id == id }) {
            let old = notices[index]
            if notice.iconHash == nil { notice.iconHash = old.iconHash }
            guard notice != old else { return .nothing }
            notices[index] = notice
            sort()
            return .shown(id, pops: !quiet && (old.title != notice.title || old.text != notice.text))
        }
        notices.append(notice)
        sort()
        if notices.count > Self.most { notices.removeLast(notices.count - Self.most) }
        return .shown(id, pops: !quiet)
    }

    /// Something ATFM itself has to say about the phone.
    mutating func add(_ notice: PhoneNotice) {
        notices.removeAll { $0.id == notice.id }
        notices.append(notice)
        sort()
    }

    @discardableResult
    mutating func remove(_ id: String) -> Bool {
        guard let index = notices.firstIndex(where: { $0.id == id }) else { return false }
        notices.remove(at: index)
        return true
    }

    /// The phone is back and says again what is there: what was known is old news.
    mutating func forget(device: String) { notices.removeAll { $0.device == device && !$0.isLocal } }

    mutating func forgetAll(device: String) { notices.removeAll { $0.device == device } }

    private mutating func sort() { notices.sort { $0.time != $1.time ? $0.time > $1.time : $0.id < $1.id } }
}

/// The call the phone is in, if any.
struct PhoneCalls {
    private(set) var current: PhoneCall?

    enum Change: Equatable { case nothing, rang, answered, ended, missed }

    mutating func take(_ packet: PhonePacket, device: String, now: Date = Date()) -> Change {
        guard let event = packet.string("event"), ["ringing", "talking", "missedCall"].contains(event) else { return .nothing }
        if packet.bool("isCancel") {
            // "That is over" — which also comes after "missed", and must not take the missed call down with it.
            guard let current, current.device == device, current.state != .missed else { return .nothing }
            self.current = nil
            return .ended
        }
        func tidy(_ key: String) -> String { String((packet.string(key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
        let picture = packet.string("phoneThumbnail").flatMap { $0.utf8.count < 700_000 ? Data(base64Encoded: $0, options: .ignoreUnknownCharacters) : nil }
        var call = PhoneCall(device: device, state: .ringing, name: tidy("contactName"), number: tidy("phoneNumber"), photo: picture, since: now)
        switch event {
        case "ringing":
            if let current, current.device == device, current.state == .ringing {      // the same call, said again
                call.since = current.since
                self.current = call
                return .nothing
            }
            self.current = call
            return .rang
        case "talking":
            call.state = .talking
            self.current = call
            return .answered
        default:
            call.state = .missed
            self.current = call
            return .missed
        }
    }

    mutating func clear() { current = nil }
}

extension PhoneBattery {
    init?(packet: PhonePacket) {
        guard let charge = packet.int("currentCharge"), (0...100).contains(charge) else { return nil }
        self.init(charge: charge, isCharging: packet.bool("isCharging"), isLow: packet.int("thresholdEvent") == 1)
    }
}

extension PhoneSignal {
    /// The first SIM that reports a signal.
    init?(packet: PhonePacket) {
        guard let all = packet.body["signalStrengths"] as? [String: Any] else { return nil }
        for key in all.keys.sorted() {
            guard let one = all[key] as? [String: Any], let bars = (one["signalStrength"] as? NSNumber)?.intValue else { continue }
            self.init(kind: one["networkType"] as? String ?? "", bars: min(4, max(0, bars)))
            return
        }
        return nil
    }
}
