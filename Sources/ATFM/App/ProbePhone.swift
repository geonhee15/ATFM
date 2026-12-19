import AppKit
import CryptoKit
import Security

/// ATFM_PROBE_PHONE=1: the phone link's parts that decide things — packets, this Mac's certificate, the pairing
/// code, which notification comes up as a card, what a call is — on made-up packets; then two made-up devices
/// inside this one process find each other on this Mac's own loopback address, connect in both directions, and
/// hand a file over. Nothing leaves the Mac, and no phone is looked for.
extension Probe {
    @MainActor
    static func probePhone() {
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if ok { passed += 1 } else { failed += 1 }
            print("  \(ok ? "✓" : "✗") \(name)\(ok ? "" : " — " + detail())")
        }
        func packet(_ json: String) -> PhonePacket { PhonePacket(line: Data(json.utf8))! }
        func wait(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
            return done()
        }

        print("packets")
        let note = packet(#"{"id":1766000000123,"type":"kdeconnect.notification","body":{"id":"0|com.example.talk|7|null|10123","appName":"카카오톡","title":"김하늘","text":"내일 몇 시에 볼까?","ticker":"김하늘: 내일 몇 시에 볼까?","time":"1766000000000","isClearable":true,"silent":false,"requestReplyId":"r-1","actions":["읽음","답장"],"payloadHash":"abc"},"payloadSize":2048,"payloadTransferInfo":{"port":1745}}"#)
        check("a notification is read", note.type == PhonePacket.notification && note.string("appName") == "카카오톡" && note.payloadSize == 2048 && note.payloadPort == 1745)
        let again = PhonePacket(line: PhonePacket(PhonePacket.ping, ["message": "안녕/ok"]).line.dropLast())
        check("what is written can be read back", again?.type == PhonePacket.ping && again?.string("message") == "안녕/ok")
        let line = PhonePacket(PhonePacket.pair, ["pair": true, "timestamp": 1_766_000_000]).line
        check("a line ends with a line break and has no other", line.last == 10 && line.dropLast().firstIndex(of: 10) == nil)
        check("an id that is a number", (try? JSONSerialization.jsonObject(with: line) as? [String: Any])?["id"] is NSNumber)
        check("\"true\" as a word counts as true", packet(#"{"type":"kdeconnect.telephony","body":{"isCancel":"true"}}"#).bool("isCancel") && packet(#"{"type":"x","body":{"isCancel":true}}"#).bool("isCancel") && !packet(#"{"type":"x","body":{"isCancel":"false"}}"#).bool("isCancel"))
        check("not a packet", PhonePacket(line: Data("hello".utf8)) == nil && PhonePacket(line: Data(#"{"body":{}}"#.utf8)) == nil)
        let good = String(repeating: "a", count: 32)
        check("device ids: 32 to 38 letters, digits, _ and -", PhoneWho.isValid(id: good) && PhoneWho.isValid(id: "_" + good + "-0123") && !PhoneWho.isValid(id: String(good.dropLast())) && !PhoneWho.isValid(id: good + "1234567") && !PhoneWho.isValid(id: good.dropLast() + ".") && !PhoneWho.isValid(id: good.dropLast() + "한"))
        check("names lose what the protocol forbids", PhoneWho.clean(name: "하늘의 \"Mac\" (집); 1.5!") == "하늘의 Mac 집 15" && PhoneWho.clean(name: String(repeating: "가", count: 50)).count == 32)
        let target = PhoneWho(id: String(repeating: "b", count: 32), name: "폰", type: "phone", version: 8, tcpPort: 1716)
        let hello = PhoneWho.packet(id: good, name: "맥", type: "laptop", tcpPort: 1717, target: target)
        check("this Mac's card says what it takes and sends", hello.int("protocolVersion") == 8 && hello.int("tcpPort") == 1717 && (hello.body["incomingCapabilities"] as? [String])?.contains(PhonePacket.notification) == true
              && (hello.body["outgoingCapabilities"] as? [String])?.contains(PhonePacket.notificationReply) == true && hello.string("targetDeviceId") == target.id && hello.int("targetProtocolVersion") == 8)
        let read = PhoneWho(packet: PhonePacket(line: hello.line.dropLast())!)
        check("…and is read back", read?.id == good && read?.name == "맥" && read?.type == "laptop" && read?.tcpPort == 1717 && read?.target == target.id && read?.targetVersion == 8)
        check("a phone writes the version it wants as a word", PhoneWho(packet: packet(#"{"type":"kdeconnect.identity","body":{"deviceId":"\#(good)","deviceName":"폰","deviceType":"phone","protocolVersion":8,"tcpPort":1716,"targetDeviceId":"x","targetProtocolVersion":"8"}}"#))?.targetVersion == 8)
        check("a card with a bad id is not taken", PhoneWho(packet: packet(#"{"type":"kdeconnect.identity","body":{"deviceId":"short","deviceName":"폰","protocolVersion":8}}"#)) == nil)
        var lines = PhoneLines()
        lines.add(Data("{\"a\":1}\n{\"b\"".utf8))
        let first = lines.next(), none = lines.next()
        lines.add(Data(":2}\n\n".utf8))
        let second = lines.next(), empty = lines.next()
        check("lines come out whole, however the bytes arrive", first == Data("{\"a\":1}".utf8) && none == nil && second == Data("{\"b\":2}".utf8) && empty == Data() && lines.next() == nil)

        print("keys")
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("atfm-phone-probe-\(getpid())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let made = PhoneKeys.load(directory: root.appendingPathComponent("a"))
        check("a key and a certificate are made", made?.isNew == true && made.map { PhoneWho.isValid(id: $0.keys.deviceID) } == true)
        if let keys = made?.keys {
            let file = root.appendingPathComponent("a/identity.json")
            let mode = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber
            check("the key file is for this user only", mode?.intValue == 0o600, "\(String(describing: mode))")
            let againKeys = PhoneKeys.load(directory: root.appendingPathComponent("a"))
            check("…and is the same the next time", againKeys?.isNew == false && againKeys?.keys.deviceID == keys.deviceID && againKeys?.keys.certificate == keys.certificate)
            let parsed = SecCertificateCreateWithData(nil, keys.certificate as CFData)
            check("the system reads the certificate", parsed != nil)
            check("its name is the device id", parsed.flatMap { SecCertificateCopySubjectSummary($0) as String? } == keys.deviceID)
            let bytes = Array(keys.certificate)
            var verified = false
            if let parsed, let key = SecCertificateCopyKey(parsed), let whole = DER.read(bytes, at: 0), let body = DER.read(bytes, at: whole.content.lowerBound),
               let algorithm = DER.read(bytes, at: body.end), let signature = DER.read(bytes, at: algorithm.end), signature.tag == 0x03 {
                let signed = Data(bytes[whole.content.lowerBound..<body.end]), mark = Data(bytes[(signature.content.lowerBound + 1)..<signature.content.upperBound])
                verified = SecKeyVerifySignature(key, .ecdsaSignatureMessageX962SHA256, signed as CFData, mark as CFData, nil)
                let point = SecKeyCopyExternalRepresentation(key, nil) as Data?
                check("the public key is found in it", point.map { keys.publicKeyInfo.count == 91 && keys.publicKeyInfo.suffix(65) == $0 } == true, "\(keys.publicKeyInfo.count)")
            }
            check("it is signed with its own key", verified)
            var trust: SecTrust?
            if let parsed { SecTrustCreateWithCertificates(parsed, SecPolicyCreateBasicX509(), &trust) }
            var dates = false
            if let trust {
                SecTrustSetAnchorCertificates(trust, [parsed!] as CFArray)
                dates = SecTrustEvaluateWithError(trust, nil)
            }
            check("…and holds as its own anchor today", dates)
        }
        // Two certificates made beforehand with made-up ids: the phone's kind (P-384, SHA-512) and this Mac's kind.
        let phoneCert = Data(base64Encoded: "MIIBzDCCAVECCQCmfB1ql6fiDjAKBggqhkjOPQQDBDBPMSkwJwYDVQQDDCBmZWRjYmE5ODc2NTQzMjEwZmVkY2JhOTg3NjU0MzIxMDEUMBIGA1UECwwLS0RFIENvbm5lY3QxDDAKBgNVBAoMA0tERTAeFw0yNjEyMTkwOTUyMDBaFw0zNjEyMTYwOTUyMDBaME8xKTAnBgNVBAMMIGZlZGNiYTk4NzY1NDMyMTBmZWRjYmE5ODc2NTQzMjEwMRQwEgYDVQQLDAtLREUgQ29ubmVjdDEMMAoGA1UECgwDS0RFMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEMPHQ9QNTujGh1FxUnSoNVJ8xHmr0IxUY5EhHLC8YOnqRJ5JraCN0j4tQedtq9UnW7cC7BZI3wx6RTcCRmCq40Tx9zKpcLlTYduHwcQx4zXkGqf3lsl1rjdO+0ZZ5uXOuMAoGCCqGSM49BAMEA2kAMGYCMQCJnI3Nv+OT767kBz2dxGbPRQXzM5m7WdKR0ykS9F0mDAEzRMuAjuNUwyuDmJsTDxkCMQCpkUDaREARZKsqIjpAaqUuM7dg+HhStE0cQHtGQ4+IZxnnr6Hh1+NItdgUy7PAg04=")!, macCert = Data(base64Encoded: "MIIBkTCCATigAwIBAgIIBfVFvfwv6YUwCgYIKoZIzj0EAwIwTzEMMAoGA1UECgwDS0RFMRQwEgYDVQQLDAtLREUgQ29ubmVjdDEpMCcGA1UEAwwgMDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWYwHhcNMjUxMjE5MDk1MjAwWhcNMzYxMjE2MDk1MjAwWjBPMQwwCgYDVQQKDANLREUxFDASBgNVBAsMC0tERSBDb25uZWN0MSkwJwYDVQQDDCAwMTIzNDU2Nzg5YWJjZGVmMDEyMzQ1Njc4OWFiY2RlZjBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABEZTdZatQs2zEidVQ8KnizkVwTZP2Rxtu75/1Pdv55uJqrMetmkvxa06gmTs3hL/m3wsTgMzD9zLV9UGCG4YqBowCgYIKoZIzj0EAwIDRwAwRAIgB8Df3Z2WTldBKbpuUSOnwDtJ9lxSJrz02Df4LIqdkNUCIAiy6MzpYGcJWAYsqfS/bewGqZVpIsQfSo/FL1BBb24O")!
        let phoneInfo = DER.publicKeyInfo(ofCertificate: phoneCert), macInfo = DER.publicKeyInfo(ofCertificate: macCert)
        func sha(_ data: Data?) -> String { data.map { SHA256.hash(data: $0).prefix(8).map { String(format: "%02x", $0) }.joined() } ?? "-" }
        check("the public key of a phone's certificate, as openssl reads it", phoneInfo?.count == 120 && sha(phoneInfo) == "3a466f447df55106", "\(phoneInfo?.count ?? -1) \(sha(phoneInfo))")
        check("…and of a Mac's", macInfo?.count == 91 && sha(macInfo) == "d06ea391d8450913", "\(macInfo?.count ?? -1) \(sha(macInfo))")
        if let phoneInfo, let macInfo {
            check("the pairing code, as worked out by hand", PhoneKeys.verificationKey(macInfo, phoneInfo, timestamp: 1_766_000_000) == "1D89E7C3", PhoneKeys.verificationKey(macInfo, phoneInfo, timestamp: 1_766_000_000))
            check("…the same from either side", PhoneKeys.verificationKey(phoneInfo, macInfo, timestamp: 1_766_000_000) == "1D89E7C3")
            check("…and without the time for an older phone", PhoneKeys.verificationKey(macInfo, phoneInfo, timestamp: nil) == "69478DE1")
        }
        check("something that is no certificate", DER.publicKeyInfo(ofCertificate: Data([0x30, 0x03, 0x02, 0x01, 0x05])) == nil && DER.publicKeyInfo(ofCertificate: Data()) == nil && DER.publicKeyInfo(ofCertificate: Data([0x30, 0x84, 0xff, 0xff, 0xff, 0xff])) == nil)

        print("notifications")
        let now = Date(timeIntervalSince1970: 1_766_000_100)
        var book = PhoneBook()
        let id = PhoneBook.id(device: "d", key: "0|com.example.talk|7|null|10123")
        check("a new one comes up", book.take(note, device: "d", now: now) == .shown(id, pops: true))
        let kept = book.notice(id)
        check("…with what it said", kept?.app == "카카오톡" && kept?.title == "김하늘" && kept?.text == "내일 몇 시에 볼까?" && kept?.canReply == true && kept?.actions == ["읽음", "답장"] && kept?.iconHash == "abc"
              && kept?.time == Date(timeIntervalSince1970: 1_766_000_000) && kept?.isClearable == true)
        check("the same again changes nothing", book.take(note, device: "d", now: now) == .nothing)
        var more = note
        more.body["text"] = "지금 통화 가능해?"
        more.body["payloadHash"] = nil
        check("new words come up again", book.take(more, device: "d", now: now) == .shown(id, pops: true) && book.notice(id)?.text == "지금 통화 가능해?" && book.notices.count == 1)
        check("…and keep the picture they had", book.notice(id)?.iconHash == "abc")
        var flags = more
        flags.body["isClearable"] = false
        check("a change that says nothing new stays quiet", book.take(flags, device: "d", now: now) == .shown(id, pops: false) && book.notice(id)?.isClearable == false)
        let old = packet(#"{"type":"kdeconnect.notification","body":{"id":"old","appName":"Gmail","title":"도서관","text":"책이 도착했습니다","time":"1765990000000","silent":true}}"#)
        check("what was there before stays quiet", book.take(old, device: "d", now: now) == .shown(PhoneBook.id(device: "d", key: "old"), pops: false))
        check("newest first", book.notices.map(\.key) == ["0|com.example.talk|7|null|10123", "old"])
        check("the same key on another phone is another notification", book.take(old, device: "e", now: now) == .shown(PhoneBook.id(device: "e", key: "old"), pops: false) && book.notices.count == 3)
        check("taken away on the phone, gone here", book.take(packet(#"{"type":"kdeconnect.notification","body":{"id":"old","isCancel":true}}"#), device: "d") == .removed(PhoneBook.id(device: "d", key: "old")) && book.notices.count == 2)
        check("…once", book.take(packet(#"{"type":"kdeconnect.notification","body":{"id":"old","isCancel":true}}"#), device: "d") == .nothing)
        check("without an id it is nothing", book.take(packet(#"{"type":"kdeconnect.notification","body":{"appName":"x","title":"y"}}"#), device: "d") == .nothing)
        _ = book.take(packet(#"{"type":"kdeconnect.notification","body":{"id":"t","appName":"메시지","ticker":"한빛택배: 오늘 도착"}}"#), device: "d", now: now)
        check("only a ticker: its words are the text", book.notice(PhoneBook.id(device: "d", key: "t"))?.text == "한빛택배: 오늘 도착" && book.notice(PhoneBook.id(device: "d", key: "t"))?.time == now)
        _ = book.take(packet(#"{"type":"kdeconnect.notification","body":{"id":"p","appName":"은행"}}"#), device: "d", now: now)
        check("words the phone keeps to itself", book.notice(PhoneBook.id(device: "d", key: "p"))?.text == "내용을 가린 알림" && book.notice(PhoneBook.id(device: "d", key: "p"))?.canReply == false)
        _ = book.take(packet(#"{"type":"kdeconnect.notification","body":{"id":"f","appName":"x","title":"y","time":"1999999999000","actions":["a","b","c","d","e",7,""]}}"#), device: "d", now: now)
        check("a clock that runs ahead, and too many buttons", book.notice(PhoneBook.id(device: "d", key: "f"))?.time == now && book.notice(PhoneBook.id(device: "d", key: "f"))?.actions == ["a", "b", "c", "d"])
        book.add(PhoneNotice(id: PhoneBook.id(device: "d", key: "atfm.alarm"), device: "d", key: "atfm.alarm", app: "시계", title: "폰 알람", text: "", time: now, isLocal: true))
        book.forget(device: "d")
        check("the phone comes back: what it said is asked for again, ATFM's own stays", book.notices.map(\.key).sorted() == ["atfm.alarm", "old"])
        book.forgetAll(device: "d")
        check("unpaired: nothing of it stays", book.notices.map(\.device) == ["e"])
        var full = PhoneBook()
        for index in 0..<(PhoneBook.most + 20) {
            _ = full.take(packet(#"{"type":"kdeconnect.notification","body":{"id":"n\#(index)","appName":"x","title":"y","time":"\#(1_766_000_000_000 + index * 100)"}}"#), device: "d", now: now)
        }
        check("no more than \(PhoneBook.most) are kept, the newest", full.notices.count == PhoneBook.most && full.notices.first?.key == "n\(PhoneBook.most + 19)" && full.notices.last?.key == "n20")
        let long = packet(#"{"type":"kdeconnect.notification","body":{"id":"l","appName":"x","title":"\#(String(repeating: "가", count: 500))","text":"\#(String(repeating: "나", count: 5000))"}}"#)
        _ = full.take(long, device: "z", now: now)
        check("long words are cut", full.notice(PhoneBook.id(device: "z", key: "l"))?.title.count == PhoneBook.longestTitle && full.notice(PhoneBook.id(device: "z", key: "l"))?.text.count == PhoneBook.longestText)

        print("calls")
        var calls = PhoneCalls()
        let ring = packet(#"{"type":"kdeconnect.telephony","body":{"event":"ringing","contactName":"김하늘","phoneNumber":"010-0000-0000","phoneThumbnail":"aGVsbG8="}}"#)
        check("it rings", calls.take(ring, device: "d", now: now) == .rang && calls.current?.state == .ringing && calls.current?.who == "김하늘" && calls.current?.detail == "010-0000-0000" && calls.current?.photo == Data("hello".utf8))
        check("said again, it is the same call", calls.take(ring, device: "d", now: now.addingTimeInterval(3)) == .nothing && calls.current?.since == now)
        check("picked up", calls.take(packet(#"{"type":"kdeconnect.telephony","body":{"event":"talking","phoneNumber":"010-0000-0000"}}"#), device: "d", now: now) == .answered && calls.current?.state == .talking && calls.current?.who == "010-0000-0000" && calls.current?.detail == nil)
        check("hung up", calls.take(packet(#"{"type":"kdeconnect.telephony","body":{"event":"talking","isCancel":"true"}}"#), device: "d") == .ended && calls.current == nil)
        check("…once", calls.take(packet(#"{"type":"kdeconnect.telephony","body":{"event":"talking","isCancel":"true"}}"#), device: "d") == .nothing)
        _ = calls.take(ring, device: "d", now: now)
        check("nobody picked up", calls.take(packet(#"{"type":"kdeconnect.telephony","body":{"event":"missedCall","contactName":"김하늘"}}"#), device: "d", now: now) == .missed && calls.current?.state == .missed)
        check("…and the ringing that ends does not take that away", calls.take(packet(#"{"type":"kdeconnect.telephony","body":{"event":"ringing","isCancel":"true"}}"#), device: "d") == .nothing && calls.current?.state == .missed)
        check("a call from nobody known", calls.take(packet(#"{"type":"kdeconnect.telephony","body":{"event":"ringing"}}"#), device: "d", now: now) == .rang && calls.current?.who == "모르는 번호")
        check("an event nobody knows", calls.take(packet(#"{"type":"kdeconnect.telephony","body":{"event":"sms"}}"#), device: "d") == .nothing)
        check("another phone's \"over\" is not this call's", calls.take(packet(#"{"type":"kdeconnect.telephony","body":{"event":"ringing","isCancel":"true"}}"#), device: "e") == .nothing && calls.current != nil)

        print("battery and signal")
        check("battery", PhoneBattery(packet: packet(#"{"type":"kdeconnect.battery","body":{"currentCharge":78,"isCharging":true,"thresholdEvent":0}}"#)) == PhoneBattery(charge: 78, isCharging: true, isLow: false)
              && PhoneBattery(packet: packet(#"{"type":"kdeconnect.battery","body":{"currentCharge":12,"isCharging":false,"thresholdEvent":1}}"#))?.isLow == true
              && PhoneBattery(packet: packet(#"{"type":"kdeconnect.battery","body":{"currentCharge":-1}}"#)) == nil)
        check("signal: the first SIM that has one", PhoneSignal(packet: packet(#"{"type":"kdeconnect.connectivity_report","body":{"signalStrengths":{"2":{"networkType":"LTE","signalStrength":9},"1":{"networkType":"5G","signalStrength":3}}}}"#)) == PhoneSignal(kind: "5G", bars: 3)
              && PhoneSignal(packet: packet(#"{"type":"kdeconnect.connectivity_report","body":{"signalStrengths":{}}}"#)) == nil)

        print("the network")
        check("only the networks around this Mac", ["10.0.0.5", "172.16.3.4", "172.31.255.1", "192.168.0.24", "169.254.1.1", "127.0.0.1", "100.100.1.1"].allSatisfy(PhoneSocket.isPrivate)
              && !["8.8.8.8", "172.32.0.1", "192.169.0.1", "100.128.0.1", "1.2.3", "a.b.c.d", "256.1.1.1", ""].contains(where: PhoneSocket.isPrivate))
        check("a test run stays on this Mac", PhoneNet.scratch("21716,21720,21717").map { $0.host == "127.0.0.1" && $0.udpPort == 21716 && $0.tcpPorts == 21720...21724 && !$0.isReal && $0.announceTo?.first?.port == 21717 } == true
              && PhoneNet.scratch(nil) == nil && PhoneNet.scratch("1,2") == nil && PhoneNet.scratch("a,b,c") == nil)
        check("the real one listens where phones call", PhoneNet.lan.udpPort == 1716 && PhoneNet.lan.tcpPorts == 1716...1764 && PhoneNet.lan.isReal)

        // Two made-up devices in this process, on this Mac's own address.
        print("two devices on this Mac")
        guard let one = PhoneKeys.load(directory: root.appendingPathComponent("one"))?.keys, let two = PhoneKeys.load(directory: root.appendingPathComponent("two"))?.keys else {
            print("  ✗ keys for the two devices")
            print("phone probe: \(passed) passed, \(failed + 1) failed")
            return
        }
        let base = UInt16(30_000 + Int(getpid()) % 20_000)
        let netOne = PhoneNet(host: "127.0.0.1", udpPort: base, tcpPorts: (base + 10)...(base + 14), announceTo: [("127.0.0.1", base + 1)])
        let netTwo = PhoneNet(host: "127.0.0.1", udpPort: base + 1, tcpPorts: (base + 20)...(base + 24), announceTo: [("127.0.0.1", base)])
        let lanOne = PhoneLan(net: netOne, keys: one, name: "하나", type: "laptop"), lanTwo = PhoneLan(net: netTwo, keys: two, name: "둘", type: "phone")
        var linksOne: [PhoneLink] = [], linksTwo: [PhoneLink] = [], refusedOne: [String] = [], gotOne: [PhonePacket] = [], gotTwo: [PhonePacket] = [], closedTwo = 0
        lanOne.onLink = { link in
            link.onPacket = { gotOne.append($0) }
            linksOne.append(link)
            link.start()
        }
        lanTwo.onLink = { link in
            link.onPacket = { gotTwo.append($0) }
            link.onClose = { closedTwo += 1 }
            linksTwo.append(link)
            link.start()
        }
        lanOne.onRefused = { refusedOne.append($0) }
        check("both listen", lanOne.start() && lanTwo.start() && lanOne.tcpPort == base + 10 && lanTwo.tcpPort == base + 20)
        // Another app that speaks the same protocol may be running: the next free port is taken, as a phone does.
        let beside = PhoneLan(net: netOne, keys: one, name: "하나", type: "laptop")
        check("beside another listener, the next port", beside.start() && beside.tcpPort == base + 11, "\(beside.tcpPort)")
        beside.stop()
        _ = wait(0.3) { false }
        lanOne.announce()
        check("strangers are not let in while nobody is pairing", !wait(1.2) { !linksOne.isEmpty || !linksTwo.isEmpty })
        lanOne.update(pins: [:], linked: [], open: true)
        lanTwo.update(pins: [:], linked: [], open: true)
        lanOne.announce()           // two hears it and calls one: two speaks TLS as the server, one as the client
        check("one says \"here I am\", two calls, and both are sure who it is", wait(6) { linksOne.count == 1 && linksTwo.count == 1 })
        if let a = linksOne.first, let b = linksTwo.first {
            check("each knows the other by id and name", a.who.id == two.deviceID && a.who.name == "둘" && a.who.type == "phone" && b.who.id == one.deviceID && b.who.name == "하나")
            check("each saw the other's certificate", a.certificate == two.certificate && b.certificate == one.certificate)
            a.send(PhonePacket(PhonePacket.ping, ["message": "하나에서"]))
            b.send(PhonePacket(PhonePacket.ping, ["message": "둘에서"]))
            b.send(PhonePacket(PhonePacket.battery, ["currentCharge": 55]))
            check("packets go both ways, in order", wait(4) { gotOne.count == 2 && gotTwo.count == 1 } && gotOne.first?.string("message") == "둘에서" && gotOne.last?.int("currentCharge") == 55 && gotTwo.first?.string("message") == "하나에서")
            let big = String(repeating: "가나다라", count: 60_000)
            a.send(PhonePacket(PhonePacket.ping, ["message": big]))
            check("a long packet arrives whole", wait(6) { gotTwo.count == 2 } && gotTwo.last?.string("message") == big)
            a.close()
            check("one hangs up, two hears of it", wait(4) { closedTwo == 1 })
        }
        // The other direction, with the certificates remembered.
        linksOne = []
        linksTwo = []
        _ = wait(1.2) { false }     // "the same device within a second" is not answered
        lanOne.update(pins: [two.deviceID: two.certificate], linked: [], open: false)
        lanTwo.update(pins: [one.deviceID: one.certificate], linked: [], open: false)
        lanTwo.announce()           // one hears it and calls two
        check("the other way round, between two that remember each other", wait(6) { linksOne.count == 1 && linksTwo.count == 1 } && linksOne.first?.certificate == two.certificate && linksTwo.first?.certificate == one.certificate)
        lanOne.update(pins: [two.deviceID: two.certificate], linked: [two.deviceID], open: false)
        _ = wait(1.2) { false }
        lanTwo.announce()
        check("no second call while one is connected", !wait(1.5) { linksOne.count > 1 || linksTwo.count > 1 })
        for link in linksOne + linksTwo { link.close(quietly: true) }
        linksOne = []
        linksTwo = []
        // Somebody else under a remembered name.
        lanOne.update(pins: [two.deviceID: one.certificate], linked: [], open: false)
        _ = wait(1.2) { false }     // "the same device within a second" is not answered
        lanTwo.announce()
        check("a remembered device with another certificate is turned away", wait(6) { !refusedOne.isEmpty } && refusedOne.first == two.deviceID && linksOne.isEmpty)

        // A file handed over: a server that only the one it expects may read from.
        let filePort = base + 30
        let payload = Data((0..<70_000).map { UInt8($0 % 251) })
        func serve(expecting: Data) {
            let listener = socket(AF_INET, SOCK_STREAM, 0)
            PhoneSocket.option(listener, SOL_SOCKET, SO_REUSEADDR, 1)
            guard PhoneSocket.bind(listener, "127.0.0.1", filePort), listen(listener, 1) == 0 else { return }
            let identity = two.identity
            Thread.detachNewThread {
                defer { Darwin.close(listener) }
                guard PhoneSocket.wait(listener, for: Int16(POLLIN), until: Date().addingTimeInterval(5)) else { return }
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                defer { Darwin.close(client) }
                guard let tls = PhoneTLS(socket: client, role: .server, identity: identity), tls.handshake(timeout: 5, accept: { $0 == expecting }) else { return }
                tls.write(payload)
                tls.close()
            }
        }
        var fetched: Data??
        serve(expecting: one.certificate)
        lanOne.fetch(from: "127.0.0.1", port: Int(filePort), size: payload.count, certificate: two.certificate) { fetched = .some($0) }
        check("a file comes over a connection of its own", wait(8) { fetched != nil } && fetched == .some(payload), "\(String(describing: fetched.map { $0?.count }))")
        _ = wait(0.3) { false }
        fetched = nil
        serve(expecting: one.certificate)
        lanOne.fetch(from: "127.0.0.1", port: Int(filePort), size: payload.count, certificate: one.certificate) { fetched = .some($0) }
        check("…but not from somebody with another certificate", wait(8) { fetched != nil } && fetched == .some(nil))
        fetched = nil
        lanOne.fetch(from: "127.0.0.1", port: Int(filePort), size: PhoneLan.payloadLimit + 1, certificate: two.certificate) { fetched = .some($0) }
        check("…and nothing that large", wait(2) { fetched != nil } && fetched == .some(nil))
        lanOne.stop()
        lanTwo.stop()
        _ = wait(0.3) { false }
        let reuse = PhoneLan(net: netOne, keys: one, name: "하나", type: "laptop")
        check("stopped: the ports are free again", reuse.start())
        reuse.stop()

        print("phone probe: \(passed) passed, \(failed) failed")
    }
}
