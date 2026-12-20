import Foundation

/// What one streamed message came to.
struct ClaudeReply: Equatable {
    var text = ""
    var stopReason: String?
    var refusalCategory: String?
    /// The model that wrote the answer (another one than asked for when the API fell back).
    var model: String?
    var inputTokens = 0
    var outputTokens = 0
}

enum ClaudeError: Error, Equatable {
    /// The API answered with an error status. `type` is its `error.type`.
    case http(status: Int, type: String, message: String, retryAfter: Double?)
    /// An `error` event arrived in the middle of the stream.
    case stream(type: String, message: String)
    /// The model (and whatever it fell back to) declined.
    case refusal(category: String?)
    /// It ended without any text (cut off while thinking, for one).
    case empty(stopReason: String?)
    case badResponse
}

/// Folds the server-sent events of one streamed message into a reply. No I/O, so canned lines can be fed to it.
struct ClaudeStreamParser {
    private(set) var reply = ClaudeReply()
    private(set) var failure: ClaudeError?
    private(set) var finished = false

    mutating func consume(line: String) {
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = object["type"] as? String else { return }
        switch type {
        case "message_start":
            guard let message = object["message"] as? [String: Any] else { return }
            reply.model = message["model"] as? String
            take(usage: message["usage"])
        case "content_block_start":
            guard let block = object["content_block"] as? [String: Any], let kind = block["type"] as? String else { return }
            if kind == "fallback" {
                // Another model takes the request over on the same stream. Whatever text had already arrived
                // stays valid — the new model carries on from it.
                if let next = (block["to"] as? [String: Any])?["model"] as? String { reply.model = next }
            } else if kind == "text", let text = block["text"] as? String {
                reply.text += text
            }
        case "content_block_delta":
            guard let delta = object["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String else { return }
            reply.text += text
        case "message_delta":
            if let delta = object["delta"] as? [String: Any] {
                if let reason = delta["stop_reason"] as? String { reply.stopReason = reason }
                if let details = delta["stop_details"] as? [String: Any] { reply.refusalCategory = details["category"] as? String }
            }
            take(usage: object["usage"])
        case "message_stop":
            finished = true
        case "error":
            let error = object["error"] as? [String: Any]
            failure = .stream(type: error?["type"] as? String ?? "error", message: error?["message"] as? String ?? "")
        default:
            break       // ping, and whatever is added later
        }
    }

    /// Input is counted once (with what was read from or written to the cache); output is a running total.
    private mutating func take(usage: Any?) {
        guard let usage = usage as? [String: Any] else { return }
        if let input = usage["input_tokens"] as? Int {
            reply.inputTokens = input + (usage["cache_creation_input_tokens"] as? Int ?? 0) + (usage["cache_read_input_tokens"] as? Int ?? 0)
        }
        if let output = usage["output_tokens"] as? Int { reply.outputTokens = output }
    }

    /// The reply, or why there is none.
    func result() throws -> ClaudeReply {
        if let failure { throw failure }
        if reply.stopReason == "refusal" { throw ClaudeError.refusal(category: reply.refusalCategory) }
        guard !reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ClaudeError.empty(stopReason: reply.stopReason) }
        return reply
    }
}

/// The Messages API over plain HTTPS (there is no Swift SDK): one streamed request, one short answer.
enum ClaudeAPI {
    static let version = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Room for the thinking as well as the one line that follows it; it also bounds what one idea can cost.
    static let maxTokens = 20000

    struct Request {
        var apiKey: String
        var model: String
        var effort: String
        var system: String
        var user: String
        /// Let the API pass a declined request on to another model within the same call.
        var fallbacks: Bool
        /// Room for the thinking and the answer together; it bounds what the request can cost.
        var maxTokens = ClaudeAPI.maxTokens
    }

    /// ATFM_DEBUG_CLAUDE_URL=http://127.0.0.1:port sends requests to a stand-in server on this Mac instead.
    /// Only on scratch data (ATFM_DEBUG_DATA_DIR), and anything but a loopback address is ignored.
    static let debugBase: URL? = {
        let environment = ProcessInfo.processInfo.environment
        guard environment["ATFM_DEBUG_DATA_DIR"] != nil,
              let text = environment["ATFM_DEBUG_CLAUDE_URL"], let url = URL(string: text),
              url.scheme == "http", let host = url.host, host == "127.0.0.1" || host == "localhost" else { return nil }
        return url
    }()

    static var endpoint: URL {
        (debugBase ?? URL(string: "https://api.anthropic.com")!).appendingPathComponent("v1/messages")
    }

    static func body(_ request: Request) -> [String: Any] {
        var body: [String: Any] = [
            "model": request.model,
            "max_tokens": request.maxTokens,
            "stream": true,
            // The model decides how long to think; `effort` says how hard to try.
            "thinking": ["type": "adaptive"],
            "output_config": ["effort": request.effort],
            "system": request.system,
            "messages": [["role": "user", "content": request.user]],
        ]
        if request.fallbacks { body["fallbacks"] = "default" }
        return body
    }

    static func urlRequest(_ request: Request) throws -> URLRequest {
        var http = URLRequest(url: endpoint)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.setValue(request.apiKey, forHTTPHeaderField: "x-api-key")
        http.setValue(version, forHTTPHeaderField: "anthropic-version")
        if request.fallbacks { http.setValue(fallbackBeta, forHTTPHeaderField: "anthropic-beta") }
        http.httpBody = try JSONSerialization.data(withJSONObject: body(request))
        return http
    }

    /// No cookies, no cache, and no limit on the whole exchange — only on silence: the API keeps a stream alive
    /// with pings while the model thinks, so five quiet minutes mean the connection is gone.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 300
        configuration.timeoutIntervalForResource = 24 * 3600
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Opens the connection to the API ahead of a request that is about to be made: an empty request with no key
    /// and nothing of the user's in it. The handshake (a few tenths of a second) is then not part of the wait
    /// for the first answer. Never on scratch data.
    static func warm() {
        guard ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] == nil else { return }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/")!)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 6
        session.dataTask(with: request) { _, _, _ in }.resume()
    }

    static func send(_ request: Request) async throws -> ClaudeReply {
        let (bytes, response) = try await session.bytes(for: try urlRequest(request))
        guard let http = response as? HTTPURLResponse else { throw ClaudeError.badResponse }
        guard http.statusCode == 200 else {
            var raw = ""
            for try await line in bytes.lines {
                raw += line
                if raw.count > 16_000 { break }
            }
            throw failure(status: http.statusCode, body: raw, retryAfter: http.value(forHTTPHeaderField: "retry-after").flatMap(Double.init))
        }
        var parser = ClaudeStreamParser()
        for try await line in bytes.lines {
            parser.consume(line: line)
            if parser.finished || parser.failure != nil { break }
        }
        return try parser.result()
    }

    static func failure(status: Int, body: String, retryAfter: Double?) -> ClaudeError {
        let error = ((try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any])?["error"] as? [String: Any]
        return .http(status: status, type: error?["type"] as? String ?? "", message: error?["message"] as? String ?? "", retryAfter: retryAfter)
    }
}
