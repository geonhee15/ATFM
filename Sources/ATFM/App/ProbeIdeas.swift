import AppKit

extension Probe {
    /// ATFM_PROBE_IDEAS=1: the idea factory's parts on made-up input — the stream parser, the request that
    /// would be sent (to nobody), the tidying of answers, telling repeats apart, the prompt, and the chime as
    /// numbers. No request leaves the Mac and nothing is played.
    @MainActor static func probeIdeas() {
        // 1. The stream parser.
        func parse(_ lines: [String]) -> String {
            var parser = ClaudeStreamParser()
            for line in lines { parser.consume(line: line) }
            do {
                let reply = try parser.result()
                return "text \"\(reply.text)\" stop \(reply.stopReason ?? "-") model \(reply.model ?? "-") in \(reply.inputTokens) out \(reply.outputTokens) finished \(parser.finished ? 1 : 0)"
            } catch {
                return "threw \(error)"
            }
        }
        let start = #"data: {"type":"message_start","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":812,"output_tokens":1}}}"#
        let thinking = [
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
        ]
        let text = [
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"터미널 명령어를 "}}"#,
            "event: ping", #"data: {"type":"ping"}"#, "",
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"말로 찾는 사전"}}"#,
            #"data: {"type":"content_block_stop","index":1}"#,
        ]
        let end = [#"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":1432}}"#, #"data: {"type":"message_stop"}"#]
        print("ideas probe: stream normal    → \(parse([start] + thinking + text + end))")
        print("ideas probe: stream refusal   → \(parse([start, #"data: {"type":"message_delta","delta":{"stop_reason":"refusal","stop_details":{"type":"refusal","category":"cyber"}},"usage":{"output_tokens":3}}"#, #"data: {"type":"message_stop"}"#]))")
        print("ideas probe: stream fallback  → \(parse([start] + text + [#"data: {"type":"content_block_start","index":2,"content_block":{"type":"fallback","from":{"model":"claude-opus-5-5"},"to":{"model":"claude-opus-4-8"}}}"#, #"data: {"type":"content_block_start","index":3,"content_block":{"type":"text","text":""}}"#, #"data: {"type":"content_block_delta","index":3,"delta":{"type":"text_delta","text":"다른 모델의 답"}}"#] + end))")
        print("ideas probe: stream error     → \(parse([start, #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#]))")
        print("ideas probe: stream cut short → \(parse([start] + thinking + [#"data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"},"usage":{"output_tokens":20000}}"#, #"data: {"type":"message_stop"}"#]))")
        print("ideas probe: http 401 → \(ClaudeAPI.failure(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"},"request_id":"req_1"}"#, retryAfter: nil))")
        print("ideas probe: http 529, not JSON → \(ClaudeAPI.failure(status: 529, body: "<html>busy</html>", retryAfter: 12))")

        // 2. The request, as it would go out.
        for model in ClaudeModel.allCases {
            let request = ClaudeAPI.Request(apiKey: "probe-key-not-real", model: model.rawValue, effort: "medium", system: IdeaPrompt.system, user: "…", fallbacks: model.takesFallbacks)
            guard let http = try? ClaudeAPI.urlRequest(request), let data = http.httpBody,
                  let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            let headers = (http.allHTTPHeaderFields ?? [:]).keys.sorted().map { key -> String in
                key.lowercased() == "x-api-key" ? "\(key): (\(http.value(forHTTPHeaderField: key)?.count ?? 0) chars)" : "\(key): \(http.value(forHTTPHeaderField: key) ?? "")"
            }
            print("ideas probe: \(http.httpMethod ?? "") \(http.url?.absoluteString ?? "") · \(headers.joined(separator: " · "))")
            print("ideas probe:   body keys \(body.keys.sorted()) · model \(body["model"] ?? "") · thinking \(body["thinking"] ?? "") · output_config \(body["output_config"] ?? "") · fallbacks \(body["fallbacks"] ?? "-") · max_tokens \(body["max_tokens"] ?? "") · system \((body["system"] as? String)?.count ?? 0) chars")
        }

        // 3. Tidying answers.
        for raw in ["  터미널 명령어 사전.  ", "\"복사한 색상 팔레트\"", "#12. 시험 달력", "- **할 일 타이머**", "아이디어: 폴더 정리 알림\n\n이유는 다음과 같습니다…", "Idea: A typing race", "첫 문장입니다. " + String(repeating: "아주 긴 설명 ", count: 30), "3D 프린터 대기열", "…"] {
            print("ideas probe: clean \(raw.prefix(34).debugDescription) → \(IdeaPrompt.clean(raw).debugDescription)")
        }

        // 4. Repeats.
        let pairs = [("터미널 명령어 사전", "터미널 명령어 사전!"), ("터미널 명령어 사전", "터미널  명령어사전"), ("터미널 명령어 사전", "터미널 명령어를 찾는 사전"),
                     ("터미널 명령어 사전", "터미널 단축키 사전"), ("시험 범위를 하루치로 쪼개 주는 달력", "시험 범위를 하루 단위로 쪼개주는 달력"),
                     ("시험 범위를 하루치로 쪼개 주는 달력", "수업 녹음을 문단별 요약으로"), ("Typing race", "typing-race"), ("타이머", "타이머 앱"), ("AI", "AR")]
        for (a, b) in pairs {
            let twin = IdeaPrompt.twin(of: b, in: [Idea(number: 1, text: a, createdAt: Date())]) != nil
            print(String(format: "ideas probe: similarity %.2f %@ · \"%@\" / \"%@\"", IdeaPrompt.similarity(a, b), twin ? "REPEAT" : "new   ", a, b))
        }

        // 5. The prompt for a factory with some history, and how a long archive is cut down.
        var factory = IdeaFactory(name: "코딩", keywords: "맥 앱, 자동화, 학생이 쓸 만한 것", createdAt: Date())
        for (offset, line) in [("시험 범위를 넣으면 하루치로 쪼개 주는 달력", IdeaVerdict.approved), ("터미널 명령어 사전", .rejected), ("타자 속도 대결", .pending)].enumerated() {
            factory.ideas.append(Idea(number: offset + 1, text: line.0, createdAt: Date(), verdict: line.1))
        }
        factory.nextNumber = 4
        print("ideas probe: system prompt \(IdeaPrompt.system.count) chars · \(IdeaPrompt.angles.count) angles")
        print("ideas probe: ── user message ──\n\(IdeaPrompt.user(for: factory))\n── with a repeat to avoid ──\n\(IdeaPrompt.user(for: factory, avoid: ("터미널 명령 사전", 2)).split(separator: "\n").suffix(4).joined(separator: "\n"))\n──")
        var angles = Set<String>()
        for number in 1...IdeaPrompt.angles.count {
            factory.nextNumber = number
            if let line = IdeaPrompt.user(for: factory).split(separator: "\n").first(where: { $0.hasPrefix("이번 관점") }) { angles.insert(String(line)) }
        }
        print("ideas probe: \(angles.count) different angles over \(IdeaPrompt.angles.count) rounds")
        var big = IdeaFactory(name: "큰 공장", keywords: "x", createdAt: Date())
        for number in 1...900 {
            big.ideas.append(Idea(number: number, text: "아이디어 \(number)", createdAt: Date(), verdict: number % 3 == 0 ? .approved : (number % 3 == 1 ? .rejected : .pending)))
        }
        big.nextNumber = 901
        let history = IdeaPrompt.history(big.ideas)
        let message = IdeaPrompt.user(for: big)
        print("ideas probe: 900 ideas → \(history.lines.count) lines kept, \(history.omitted) left out · first \(history.lines.first ?? "") · last \(history.lines.last ?? "") · message \(message.count) chars")

        // 6. Run lengths.
        let now = Date()
        print("ideas probe: run lengths " + (RunLength.byTime + RunLength.byCount + [.untilOff]).map { length in
            "\(length.startTitle)=\(length.end(from: now).map { String(format: "%.0fh", $0.timeIntervalSince(now) / 3600) } ?? (length.count.map { "\($0)개" } ?? "∞"))"
        }.joined(separator: " · "))
        print("ideas probe: suggested names " + ["맥 앱, 자동화, 학생", "유튜브 쇼츠 과학 실험", "  game ideas / puzzle "].map { "\"\(IdeaFactory.suggestedName(for: $0))\"" }.joined(separator: " "))

        // 7. The keychain, with a throw-away item of its own (never the real key's).
        if ProcessInfo.processInfo.environment["ATFM_PROBE_IDEAS"] == "keychain" {
            let service = "ATFM probe (safe to delete)"
            let added = KeyVault.write("probe-value-1", to: service), first = KeyVault.read(service)
            let updated = KeyVault.write("probe-value-2", to: service), second = KeyVault.read(service)
            let removed = KeyVault.write("", to: service), gone = KeyVault.read(service)
            print("ideas probe: keychain add \(added) read \(first ?? "nil") · update \(updated) read \(second ?? "nil") · delete \(removed) read \(gone ?? "nil")")
        }

        // 8. The chime, as numbers only.
        let samples = IdeaChime.samples()
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        let peakAt = samples.firstIndex { abs($0) == peak } ?? 0
        func level(_ from: Double, _ to: Double) -> Float {
            let slice = samples[Int(from * IdeaChime.sampleRate)..<min(samples.count, Int(to * IdeaChime.sampleRate))]
            return (slice.reduce(Float(0)) { $0 + $1 * $1 } / Float(max(1, slice.count))).squareRoot()
        }
        func strength(_ hertz: Double) -> Double {          // one bin of a Fourier transform over the first 0.3 s
            let count = Int(0.3 * IdeaChime.sampleRate)
            var re = 0.0, im = 0.0
            for index in 0..<count {
                let phase = 2 * Double.pi * hertz * Double(index) / IdeaChime.sampleRate
                re += Double(samples[index]) * cos(phase); im += Double(samples[index]) * sin(phase)
            }
            return (re * re + im * im).squareRoot() / Double(count)
        }
        let tones = [440.0, 659.26, 1000, 1318.51, 2000, 2637.02, 3639.09, 5000, 7119.95]
        let wav = IdeaChime.wav()
        print(String(format: "ideas probe: chime %d samples %.2fs · peak %.3f (%.1f dBFS) at %.1f ms · first %.5f last %.5f · rms 0–0.1s %.3f, 0.4–0.5s %.3f, 1.1–1.2s %.4f",
                     samples.count, Double(samples.count) / IdeaChime.sampleRate, peak, 20 * log10(Double(peak)), Double(peakAt) / IdeaChime.sampleRate * 1000,
                     samples.first ?? 0, samples.last ?? 0, level(0, 0.1), level(0.4, 0.5), level(1.1, 1.2)))
        print("ideas probe: chime spectrum " + tones.map { String(format: "%.0fHz %.4f", $0, strength($0)) }.joined(separator: " · "))
        print("ideas probe: chime wav \(wav.count) bytes · header \(String(decoding: wav.prefix(4), as: UTF8.self))/\(String(decoding: wav[8..<12], as: UTF8.self)) · NSSound \(NSSound(data: wav).map { String(format: "%.2fs", $0.duration) } ?? "nil") · never played here")
    }
}
