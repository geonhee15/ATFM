import Foundation

/// One finished assistant message: its content blocks exactly as they came, so they can go back in the next request.
struct AssistantMessage {
    var content: [[String: Any]] = []
    var stopReason: String?
    var refusalCategory: String?
    /// The model that wrote it (another one than asked for when the API fell back).
    var model: String?
    /// The API's name for this answer: what a conversation kept on its side is carried on from.
    var id: String?
    var usage = AssistantUsage()

    struct ToolCall {
        var id: String
        var name: String
        var toolset: String?
        var input: [String: Any]
        /// The arguments did not arrive as valid JSON; the call must not be run.
        var broken: Bool
    }

    var text: String {
        content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var toolCalls: [ToolCall] {
        content.compactMap { block in
            guard block["type"] as? String == "tool_use", let id = block["id"] as? String, let name = block["name"] as? String else { return nil }
            return ToolCall(id: id, name: name, toolset: block["toolset_name"] as? String,
                            input: block["input"] as? [String: Any] ?? [:], broken: brokenInputs.contains(id))
        }
    }

    /// Web pages the answer leans on, each once, in order.
    var sources: [WebSource] {
        var seen = Set<String>(), found: [WebSource] = []
        for block in content where block["type"] as? String == "text" {
            for citation in block["citations"] as? [[String: Any]] ?? [] {
                guard let url = citation["url"] as? String, seen.insert(url).inserted else { continue }
                let title = (citation["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? URL(string: url)?.host ?? url
                found.append(WebSource(title: title, uri: url))
            }
        }
        return found
    }

    fileprivate(set) var brokenInputs: Set<String> = []

    /// The content as it goes back to the API. Unchanged — except around a fallback: what the first model was
    /// in the middle of (its thinking, calls nobody answered) is left out, the switch point itself stays.
    var replay: [[String: Any]] {
        func type(_ block: [String: Any]) -> String { block["type"] as? String ?? "" }
        var blocks = content
        if let last = blocks.lastIndex(where: { type($0) == "fallback" }) {
            let answered = Set(blocks[..<last].compactMap { type($0).hasSuffix("_tool_result") ? $0["tool_use_id"] as? String : nil })
            blocks = blocks.enumerated().filter { index, block in
                guard index < last else { return true }
                switch type(block) {
                case "text", "fallback": return true
                case "server_tool_use": return answered.contains(block["id"] as? String ?? "")
                case let kind: return kind.hasSuffix("_tool_result")
                }
            }.map(\.element)
        }
        return blocks.filter { !(type($0) == "text" && ($0["text"] as? String ?? "").isEmpty) }
    }
}

/// Puts one streamed message back together, block by block. No I/O, so canned lines can be fed to it.
struct AssistantStream {
    enum Event: Equatable {
        case text(String)
        /// A block began: "tool_use" / "server_tool_use" with the tool's name, or another kind.
        case began(kind: String, name: String?)
        /// A tool's arguments are complete.
        case called(name: String, query: String?)
    }

    private(set) var message = AssistantMessage()
    private(set) var failure: ClaudeError?
    private(set) var finished = false
    private var arguments: [Int: String] = [:]
    private var order: [Int: Int] = [:]             // the stream's block index → place in `content`
    private var handed: Set<String> = []
    /// The place in `content` of the block that ended last.
    private var ended: Int?

    /// The client tool call this event completed, if it completed one: it can be run while the rest of the
    /// answer is still on its way. Each call is handed over once; a tool the API runs itself is none of ours.
    mutating func finishedCall(_ event: Event) -> AssistantMessage.ToolCall? {
        guard case .called = event, let ended, message.content.indices.contains(ended), message.content[ended]["type"] as? String == "tool_use",
              let id = message.content[ended]["id"] as? String, let call = message.toolCalls.first(where: { $0.id == id }),
              handed.insert(id).inserted else { return nil }
        return call
    }

    mutating func consume(line: String) -> Event? {
        guard line.hasPrefix("data:"),
              let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces).data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        switch type {
        case "message_start":
            guard let start = object["message"] as? [String: Any] else { return nil }
            message.model = start["model"] as? String
            message.id = start["id"] as? String
            take(usage: start["usage"])
        case "content_block_start":
            guard let index = object["index"] as? Int, let block = object["content_block"] as? [String: Any] else { return nil }
            order[index] = message.content.count
            message.content.append(block)
            let kind = block["type"] as? String ?? ""
            if kind == "fallback", let next = (block["to"] as? [String: Any])?["model"] as? String { message.model = next }
            if kind == "text", let text = block["text"] as? String, !text.isEmpty { return .text(text) }
            return .began(kind: kind, name: block["name"] as? String)
        case "content_block_delta":
            guard let index = object["index"] as? Int, let place = order[index], let delta = object["delta"] as? [String: Any] else { return nil }
            switch delta["type"] as? String {
            case "text_delta":
                let piece = delta["text"] as? String ?? ""
                append(piece, to: "text", at: place)
                return .text(piece)
            case "thinking_delta": append(delta["thinking"] as? String ?? "", to: "thinking", at: place)
            case "signature_delta": append(delta["signature"] as? String ?? "", to: "signature", at: place)
            case "input_json_delta": arguments[index, default: ""] += delta["partial_json"] as? String ?? ""
            case "citations_delta":
                guard let citation = delta["citation"] as? [String: Any] else { return nil }
                message.content[place]["citations"] = (message.content[place]["citations"] as? [[String: Any]] ?? []) + [citation]
            default: break
            }
        case "content_block_stop":
            guard let index = object["index"] as? Int, let place = order[index] else { return nil }
            let kind = message.content[place]["type"] as? String ?? ""
            guard kind == "tool_use" || kind == "server_tool_use" else { return nil }
            ended = place
            if let raw = arguments[index], !raw.isEmpty {
                if let input = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] {
                    message.content[place]["input"] = input
                } else if let id = message.content[place]["id"] as? String {
                    message.brokenInputs.insert(id)
                }
            }
            let input = message.content[place]["input"] as? [String: Any] ?? [:]
            return .called(name: message.content[place]["name"] as? String ?? "", query: input["query"] as? String ?? input["url"] as? String)
        case "message_delta":
            if let delta = object["delta"] as? [String: Any] {
                if let reason = delta["stop_reason"] as? String { message.stopReason = reason }
                if let details = delta["stop_details"] as? [String: Any] { message.refusalCategory = details["category"] as? String }
            }
            take(usage: object["usage"])
        case "message_stop":
            finished = true
        case "error":
            let error = object["error"] as? [String: Any]
            failure = .stream(type: error?["type"] as? String ?? "error", message: error?["message"] as? String ?? "")
        default:
            break
        }
        return nil
    }

    private mutating func append(_ piece: String, to key: String, at place: Int) {
        message.content[place][key] = (message.content[place][key] as? String ?? "") + piece
    }

    /// Each field is a running total: the latest one counts.
    private mutating func take(usage: Any?) {
        guard let usage = usage as? [String: Any] else { return }
        if let count = usage["input_tokens"] as? Int { message.usage.input = count }
        if let count = usage["cache_creation_input_tokens"] as? Int { message.usage.cacheWrite = count }
        if let count = usage["cache_read_input_tokens"] as? Int { message.usage.cacheRead = count }
        if let count = usage["output_tokens"] as? Int { message.usage.output = count }
        if let tools = usage["server_tool_use"] as? [String: Any], let count = tools["web_search_requests"] as? Int { message.usage.searches = count }
    }

    /// The message — also one that stopped for a tool — or why there is none.
    func result() throws -> AssistantMessage {
        if let failure { throw failure }
        guard finished else { throw ClaudeError.stream(type: "cut_off", message: "") }
        if message.stopReason == "refusal" { throw ClaudeError.refusal(category: message.refusalCategory) }
        return message
    }
}

/// Requests with pictures, tools and a running conversation. Same server, key and session as `ClaudeAPI`.
enum AssistantAPI {
    struct Call {
        var apiKey: String
        var model: AssistantModel
        var effort: String
        /// Kept word for word through a conversation: the API's cache and the models' own thinking hang on it.
        var system: String
        var messages: [[String: Any]]
        var tools: [[String: Any]] = []
        /// A JSON schema the answer has to follow.
        var schema: [String: Any]?
        var maxTokens = 16000
        /// Whether the next request will come soon enough to read this one's beginning from the API's cache.
        var caches = true
        /// How the model thinks; nil leaves it to the model (adaptive). The live bar answers without thinking first
        /// where the model allows it: Haiku takes "disabled", Sonnet "between_tools", Opus neither.
        var thinking: [String: Any]?
        /// False: a request this model's filter declines is not handed to another one. (A request with
        /// "between_tools" cannot be: only Sonnet 5.5 takes that setting.)
        var fallback = true
        /// The conversation is kept on the API's side, so that each request carries only what is new.
        var thread: Thread?
        /// Opus only: its answer is written out faster, at twice the price.
        var fast = false
    }

    /// A conversation the API keeps for a while (a beta): the first request of one sends everything and says
    /// "create"; the ones after it name the answer they follow and send only what came since — no instructions,
    /// no tools, and none of the pictures that went before. What the server keeps it may also lose: a request
    /// that cannot be carried on says so, and the whole conversation is sent again (`ThreadTrouble`).
    enum Thread: Equatable {
        case create
        case carryOn(after: String)

        static let beta = "message-threads-2026-08-12"
    }

    /// A request that was to carry a kept conversation on, or begin one, was turned down as such.
    struct ThreadTrouble: Error {
        /// The API's word for it, where it gave one ("thread_not_found" when what it kept is gone).
        var code: String
        var underlying: Error
        /// What the server kept ran out: nothing is wrong with keeping conversations there.
        var isExpiry: Bool { code == "thread_not_found" }
    }

    static func body(_ call: Call) -> [String: Any] {
        var output: [String: Any] = ["effort": call.effort]
        if let schema = call.schema { output["format"] = ["type": "json_schema", "schema": schema] }
        var system: [String: Any] = ["type": "text", "text": call.system]
        if call.caches { system["cache_control"] = ["type": "ephemeral"] }
        var body: [String: Any] = [
            "model": call.model.rawValue, "max_tokens": call.maxTokens, "stream": true,
            "thinking": call.thinking ?? ["type": "adaptive"], "output_config": output,
            "messages": call.messages,
        ]
        // A request one model's safety filter declines is handed to another within the same call.
        if call.model.hasFallback, call.fallback { body["fallbacks"] = "default" }
        if call.fast, call.model.hasFastMode { body["speed"] = "fast" }
        // A conversation: cache up to its end. (In a kept conversation every request says the same here.)
        if !call.tools.isEmpty, call.caches { body["cache_control"] = ["type": "ephemeral"] }
        switch call.thread {
        case .carryOn(let id):
            // The instructions and the tools are on the server already; sending them again is an error.
            body["thread"] = ["type": "continue", "previous_message_id": id]
            return body
        case .create:
            body["thread"] = ["type": "create"]
        case nil:
            break
        }
        body["system"] = [system]
        if !call.tools.isEmpty { body["tools"] = call.tools }
        return body
    }

    /// The betas a request asks for, in one fixed order: a kept conversation has to name the same ones every time.
    static func betas(_ call: Call) -> [String] {
        var betas: [String] = []
        if call.thread != nil { betas.append(Thread.beta) }
        if call.model.hasFallback, call.fallback { betas.append(ClaudeAPI.fallbackBeta) }
        return betas
    }

    static func urlRequest(_ call: Call) throws -> URLRequest {
        var http = URLRequest(url: ClaudeAPI.endpoint)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.setValue(call.apiKey, forHTTPHeaderField: "x-api-key")
        http.setValue(ClaudeAPI.version, forHTTPHeaderField: "anthropic-version")
        let betas = betas(call)
        if !betas.isEmpty { http.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta") }
        http.httpBody = try JSONSerialization.data(withJSONObject: body(call))
        return http
    }

    /// What a request that carried a kept conversation was turned down for, if it was turned down as that: the
    /// API's own code where it gives one, and otherwise any plain "no" to the request itself (a conversation that
    /// cannot be kept there at all looks like nothing else).
    static func threadTrouble(status: Int, body: String, call: Call) -> String? {
        guard call.thread != nil, [400, 404, 409, 422].contains(status) else { return nil }
        let error = ((try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any])?["error"] as? [String: Any]
        if let code = (error?["details"] as? [String: Any])?["error_code"] as? String, code.hasPrefix("thread") { return code }
        let message = (error?["message"] as? String ?? "").lowercased()
        if message.contains("thread") { return "thread" }
        // A request that is wrong in itself would be wrong without the conversation too: sent once more that way, it says so.
        return status == 404 ? "thread_not_found" : "request"
    }

    @MainActor
    static func send(_ call: Call, onEvent: ((AssistantStream.Event) -> Void)? = nil,
                     onCall: ((AssistantMessage.ToolCall) -> Void)? = nil) async throws -> AssistantMessage {
        let (bytes, response) = try await ClaudeAPI.session.bytes(for: try urlRequest(call))
        guard let http = response as? HTTPURLResponse else { throw ClaudeError.badResponse }
        guard http.statusCode == 200 else {
            var raw = ""
            for try await line in bytes.lines {
                raw += line
                if raw.count > 16_000 { break }
            }
            let failure = ClaudeAPI.failure(status: http.statusCode, body: raw, retryAfter: http.value(forHTTPHeaderField: "retry-after").flatMap(Double.init))
            if let code = threadTrouble(status: http.statusCode, body: raw, call: call) { throw ThreadTrouble(code: code, underlying: failure) }
            throw failure
        }
        var stream = AssistantStream()
        for try await line in bytes.lines {
            if let event = stream.consume(line: line) {
                onEvent?(event)
                if let onCall, let call = stream.finishedCall(event) { onCall(call) }
            }
            if stream.finished || stream.failure != nil { break }
        }
        try Task.checkCancellation()
        return try stream.result()
    }

    /// In words, for whoever is waiting.
    static func words(for error: Error) -> String {
        switch error {
        case ClaudeError.http(let status, let type, let detail, _):
            switch status {
            case 401: return "API 키가 올바르지 않아. 아이디어 공장 탭에서 키를 다시 넣어 줘."
            case 402: return "API 크레딧이 부족해. Console에서 충전하면 다시 도와줄 수 있어."
            case 403: return "이 키로는 이 모델을 쓸 수 없대."
            case 413: return "보낸 게 너무 커. 첨부를 줄여서 다시 보내 줘."
            case 429: return "요청이 너무 잦대. 잠시 뒤에 다시 해 줘."
            case 400, 404: return "요청이 거절됐어 (\(type.isEmpty ? String(status) : type)): \(String(detail.prefix(160)))"
            default: return status == 529 ? "Claude가 지금 붐벼. 잠시 뒤에 다시 해 줘." : "서버 오류(\(status))가 났어. 잠시 뒤에 다시 해 줘."
            }
        case ClaudeError.stream(let type, _):
            return type == "overloaded_error" ? "Claude가 지금 붐벼. 잠시 뒤에 다시 해 줘." : "답이 오다가 끊겼어. 다시 보내 줘."
        case ClaudeError.refusal: return "이건 Claude가 도울 수 없대."
        case ClaudeError.empty: return "답이 비어서 왔어. 다시 보내 줘."
        case is URLError: return "네트워크에 연결하지 못했어. 잠시 뒤에 다시 해 줘."
        default: return "알 수 없는 문제가 생겼어. 다시 해 줘."
        }
    }
}
