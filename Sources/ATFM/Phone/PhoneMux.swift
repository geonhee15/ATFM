import Foundation

/// Several streams over one Bluetooth serial connection, the way the KDE Connect app does it.
///
/// Every message starts with nineteen bytes: what it is, how many bytes follow, and the stream it is about. A side
/// may only write to a stream as many bytes as the other side has said it will take, so a stream nobody reads
/// cannot hold up the others. Packets go over one stream that is always there; a file that comes with a packet
/// gets a stream of its own, opened by whoever sends the file and closed when all of it has been sent.
///
/// This holds no connection: it is handed the bytes that came in and hands back the bytes to send.
struct PhoneMux {
    /// The stream packets go over.
    static let main = UUID(uuidString: "a0d0aaf4-1072-4d81-aa35-902a954b1266")!
    /// How much may be under way on one stream. The phone app keeps exactly this much room for a stream and
    /// ends the connection when it is sent more than it asked for, so this is never offered more than.
    static let window = 4096
    static let mostStreams = 32

    enum Event: Equatable {
        case data(UUID, Data)
        case opened(UUID)
        case closed(UUID)
    }

    private enum Kind: UInt8 {
        case version = 0, open, close, read, write
    }

    private struct Stream {
        /// What the other side may still send.
        var asked = 0
        /// What may still be sent to the other side.
        var free = 0
        var waiting = Data()
    }

    private var input = Data()
    private var streams: [UUID: Stream] = [PhoneMux.main: Stream()]
    private var heardVersion = false
    /// The other side did not keep to the rules: nothing more is read, and the connection is to be closed.
    private(set) var isBroken = false

    /// Bytes that could not be sent yet because the other side has not made room for them.
    func waiting(on id: UUID = PhoneMux.main) -> Int { streams[id]?.waiting.count ?? 0 }

    // MARK: Out

    /// The first bytes of a connection: the version that is spoken, and room for the first packets.
    mutating func start() -> Data {
        streams[Self.main, default: Stream()].asked = Self.window
        return Self.message(.version, UUID(uuid: UUID_NULL), Data([0, 1, 0, 1])) + Self.message(.read, Self.main, Self.number(Self.window))
    }

    /// Bytes for a stream. What can go out now comes back; the rest follows when the other side makes room.
    mutating func write(_ data: Data, on id: UUID = PhoneMux.main) -> Data {
        guard !isBroken, var stream = streams[id] else { return Data() }
        stream.waiting.append(data)
        let out = Self.flush(&stream, id)
        streams[id] = stream
        return out
    }

    private static func flush(_ stream: inout Stream, _ id: UUID) -> Data {
        var out = Data()
        while stream.free > 0, !stream.waiting.isEmpty {
            let count = min(stream.free, stream.waiting.count, window)
            out.append(message(.write, id, Data(stream.waiting.prefix(count))))
            stream.waiting = Data(stream.waiting.dropFirst(count))
            stream.free -= count
        }
        return out
    }

    private static func number(_ value: Int) -> Data { Data([UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]) }

    private static func message(_ kind: Kind, _ id: UUID, _ body: Data = Data()) -> Data {
        var data = Data([kind.rawValue]) + number(body.count)
        withUnsafeBytes(of: id.uuid) { data.append(contentsOf: $0) }
        return data + body
    }

    // MARK: In

    /// What came in. `events`: what it means; `out`: what has to be sent because of it (more room for the other
    /// side, and what was waiting for room).
    mutating func take(_ bytes: Data) -> (events: [Event], out: Data) {
        var events: [Event] = []
        var out = Data()
        guard !isBroken else { return (events, out) }
        input.append(bytes)
        var at = 0
        let all = [UInt8](input)
        reading: while all.count - at >= 19 {
            let length = Int(all[at + 1]) << 8 | Int(all[at + 2])
            let id = all.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(fromByteOffset: at + 3, as: uuid_t.self)) }
            let body = at + 19
            let kind = Kind(rawValue: all[at])
            guard heardVersion || kind == .version else {
                isBroken = true
                break
            }
            switch kind {
            case .version:
                guard length >= 4 else {
                    isBroken = true
                    break reading
                }
                guard all.count - body >= length else { break reading }
                let lowest = Int(all[body]) << 8 | Int(all[body + 1]), highest = Int(all[body + 2]) << 8 | Int(all[body + 3])
                guard lowest <= 1, highest >= 1 else {
                    isBroken = true
                    break reading
                }
                heardVersion = true
                at = body + length
            case .open:
                guard length == 0, id != Self.main, streams.count <= Self.mostStreams else {
                    isBroken = true
                    break reading
                }
                // Room at once, whether anybody wants the file or not: the phone sends nothing else until the file is through.
                streams[id] = Stream(asked: Self.window)
                out.append(Self.message(.read, id, Self.number(Self.window)))
                events.append(.opened(id))
                at = body
            case .close:
                guard length == 0, id != Self.main else {
                    isBroken = true
                    break reading
                }
                if streams.removeValue(forKey: id) != nil { events.append(.closed(id)) }
                at = body
            case .read:
                guard length == 2 else {
                    isBroken = true
                    break reading
                }
                guard all.count - body >= 2 else { break reading }
                if var stream = streams[id] {
                    stream.free = min(stream.free + (Int(all[body]) << 8 | Int(all[body + 1])), 1 << 20)
                    out.append(Self.flush(&stream, id))
                    streams[id] = stream
                }
                at = body + 2
            case .write:
                guard length <= Self.window else {
                    isBroken = true
                    break reading
                }
                guard all.count - body >= length else { break reading }
                if var stream = streams[id], length > 0 {
                    stream.asked = max(0, stream.asked - length)
                    events.append(.data(id, Data(all[body..<(body + length)])))
                    if stream.asked <= Self.window / 2 {
                        out.append(Self.message(.read, id, Self.number(Self.window - stream.asked)))
                        stream.asked = Self.window
                    }
                    streams[id] = stream
                }
                at = body + length
            case nil:
                isBroken = true
                break reading
            }
        }
        input = isBroken ? Data() : Data(all[at...])
        return (events, out)
    }
}
