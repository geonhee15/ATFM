import Foundation
import Security

extension Probe {
    /// Part of ATFM_PROBE_IDEAS: the key that arrives late, on a made-up keychain that answers when the probe says
    /// so (the real one is never asked). While it is silent nothing waits for it, "not yet" is told apart from
    /// "none", and what was put off goes on when the key is in.
    @MainActor static func probeKeyWait() {
        print("ideas probe: 늦게 오는 키 (가짜 키체인)")
        guard IdeaFactoryCenter.scratch, let folder = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] else {
            print("    SKIP ATFM_DEBUG_DATA_DIR이 없어서 건너뜀 (실제 키체인은 건드리지 않음)")
            return
        }
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print("    \(ok ? "ok  " : "FAIL") \(name)")
            if !ok { failures += 1 }
        }
        func settle(for seconds: TimeInterval = 3, _ done: () -> Bool) {
            let until = Date().addingTimeInterval(seconds)
            while !done(), Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        /// A keychain whose answers the probe hands out one by one.
        @MainActor final class Gate {
            var waiting: [CheckedContinuation<KeyVault.Lookup, Never>] = []
            var asked = 0
            func ask() async -> KeyVault.Lookup {
                asked += 1
                return await withCheckedContinuation { waiting.append($0) }
            }
            func answer(_ lookup: KeyVault.Lookup) { if !waiting.isEmpty { waiting.removeFirst().resume(returning: lookup) } }
        }
        func make(_ name: String) -> (IdeaFactoryCenter, AssistantCenter, Gate) {
            let directory = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("key-probe-\(name)")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let gate = Gate()
            let ideas = IdeaFactoryCenter(directory: directory, keychain: { await gate.ask() })
            let assistant = AssistantCenter(directory: directory)
            assistant.key = { [weak ideas] in ideas?.apiKey ?? "" }
            assistant.keyStatus = { [weak ideas] in ideas?.keyStatus ?? .known }
            assistant.rereadKey = { [weak ideas] in ideas?.readKey() }
            ideas.keyChanged = { [weak assistant] in assistant?.keyChanged() }
            return (ideas, assistant, gate)
        }
        let key = "probe-key-not-real"

        // 1. Still being read: nothing waits, and nobody is told to put a key in.
        let began = Date()
        let (ideas, assistant, gate) = make("late")
        var told: [String] = []
        assistant.notify = { text, _ in told.append(text) }
        check("키체인이 답하기 전에도 바로 만들어짐", Date().timeIntervalSince(began) < 1 && ideas.keyStatus == .reading && ideas.keyIsLoading && !ideas.hasKey)
        settle { gate.asked == 1 }
        check("키체인에는 한 번만 물음", gate.asked == 1)
        ideas.readKey()
        settle(for: 0.05) { false }
        check("답을 기다리는 동안 또 묻지 않음", gate.asked == 1)
        assistant.setWatching(true, told: false)
        check("읽는 중에 켠 상시 감시: 말없이 미룸", !assistant.isWatching && assistant.watchesOnceKeyed && told.isEmpty)
        check("읽는 중의 말은 \"키를 넣어 달라\"가 아님", assistant.keyWords().contains("읽는 중") && assistant.keyWords(casual: true).contains("읽는 중") && !assistant.keyWords().contains("넣어"))
        assistant.toggleWatching()
        check("읽는 중에 직접 켜면: 읽히는 대로 켠다고 알림", told.count == 1 && told[0].contains("읽히는 대로") && !assistant.isWatching)
        assistant.talk.wake()
        check("라이브 바: 깨우면 읽는 중이라고 말함", assistant.talk.note == assistant.keyWords(casual: true) && assistant.talk.note?.contains("읽는 중") == true)

        // 2. The key is in: what was put off goes on.
        gate.answer(.found(key))
        settle { ideas.keyStatus == .known }
        check("키가 오면: 있음", ideas.keyStatus == .known && ideas.hasKey && ideas.apiKey == key && assistant.hasKey)
        check("미뤄 둔 상시 감시가 켜짐", assistant.isWatching && !assistant.watchesOnceKeyed)
        check("라이브 바의 \"읽는 중\"이 사라짐", assistant.talk.note == nil)
        assistant.setWatching(false, told: false)
        assistant.talk.sleep()

        // 3. The keychain says no: not "no key" either, and asking again works.
        let (kept, keptAssistant, keptGate) = make("refused")
        var keptTold: [String] = []
        keptAssistant.notify = { text, _ in keptTold.append(text) }
        keptAssistant.setWatching(true, told: false)
        settle { keptGate.asked == 1 }
        keptGate.answer(.refused(errSecAuthFailed))
        settle { kept.keyStatus == .refused }
        check("거부: 키 없음과 구분됨", kept.keyStatus == .refused && !kept.hasKey && !kept.keyIsLoading && keptAssistant.keyWords().contains("내주지 않았"))
        check("거부: 감시는 켜지 않되, 켜 달라던 것은 기억함", !keptAssistant.isWatching && keptAssistant.watchesOnceKeyed && keptTold.isEmpty)
        keptAssistant.toggleWatching()
        check("거부된 뒤에 직접 켜면: 내주지 않았다고 알림", keptTold.count == 1 && keptTold[0].contains("내주지 않았") && !keptAssistant.isWatching)
        keptAssistant.rereadKey?()
        check("다시 읽기: 다시 읽는 중", kept.keyStatus == .reading)
        settle { keptGate.asked == 2 }
        keptGate.answer(.found(key))
        settle { kept.keyStatus == .known }
        check("다시 읽기: 이번에는 키가 오고, 미뤄 둔 감시가 켜짐", keptGate.asked == 2 && kept.hasKey && kept.apiKey == key && keptAssistant.isWatching && !keptAssistant.watchesOnceKeyed)
        keptAssistant.setWatching(false, told: false)

        // 4. A key typed in while the keychain was silent wins over whatever the keychain says later.
        for (name, late) in [("typed-found", KeyVault.Lookup.found("older-key-not-real")), ("typed-missing", .missing), ("typed-refused", .refused(errSecAuthFailed))] {
            let (typed, _, typedGate) = make(name)
            settle { typedGate.asked == 1 }
            typed.saveAPIKey("  typed-key-not-real \n")
            let before = typed.keyStatus == .known && typed.apiKey == "typed-key-not-real"
            typedGate.answer(late)
            settle(for: 0.1) { false }
            check("읽는 중에 넣은 키가 남음 (\(name))", before && typed.keyStatus == .known && typed.apiKey == "typed-key-not-real")
        }

        // 5. No key at all, and a run on made-up data without a made-up keychain.
        let (empty, emptyAssistant, emptyGate) = make("none")
        emptyAssistant.setWatching(true, told: false)
        settle { emptyGate.asked == 1 }
        emptyGate.answer(.missing)
        settle { empty.keyStatus == .known }
        check("키가 없음: 그때에야 \"키를 넣어 달라\"", empty.keyStatus == .known && !empty.hasKey && emptyAssistant.keyWords().contains("넣어 주세요"))
        check("키가 없음: 미뤄 둔 감시는 없던 일로", !emptyAssistant.isWatching && !emptyAssistant.watchesOnceKeyed)
        empty.saveAPIKey(key)
        check("그 뒤에 키를 넣어도 감시가 저절로 켜지지는 않음", empty.hasKey && !emptyAssistant.isWatching)
        let plain = IdeaFactoryCenter(directory: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("key-probe-plain"))
        check("가짜 키체인이 없는 테스트 실행: 읽지 않고 바로 앎", plain.keyStatus == .known && !plain.keyIsLoading)

        // 6. The vault's own queue standing still (as during a question to the user) holds the main thread up for nothing.
        var answered: KeyVault.Lookup?
        let asked = Date()
        Task { @MainActor in answered = await KeyVault.pretend(.missing, after: 0.4) }
        var spins = 0
        settle {
            spins += 1
            return answered != nil
        }
        let took = Date().timeIntervalSince(asked)
        check("키체인이 0.4초 멈춰 있는 동안 메인 스레드는 \(spins)바퀴 돎", answered == .missing && took >= 0.35 && took < 2 && spins >= 10)

        print(failures == 0 ? "ideas probe: 늦게 오는 키 PASS" : "ideas probe: 늦게 오는 키 FAIL (\(failures))")
    }
}
