import AppKit

/// Moves the mouse and types for the user: one task at a time, only after the user pressed "허락", and never a
/// moment longer than the user keeps their own hands off — any touch of the mouse or keyboard ends it.
@MainActor
final class AssistantHands {
    enum Stop: Error {
        case notAllowed                 // no Accessibility permission
        case touched                    // the user took over
        case secret                     // a password field, a password manager or a system prompt is in front
        case tooLong

        var words: String {
            switch self {
            case .notAllowed: return "손쉬운 사용 권한이 없어서 대신 움직일 수 없음"
            case .touched: return "사용자가 마우스나 키보드를 건드려서 멈춤"
            case .secret: return "비밀번호 입력칸, 시스템 확인 창, 시스템 설정처럼 대신 만지지 않는 화면이 나와서 멈춤. 사용자가 직접 해야 함"
            case .tooLong: return "정해진 걸음 수를 다 써서 멈춤"
            }
        }
    }

    /// One thing the model asked for could not be done; it is told so and may try something else.
    struct Refused: Error { var reason: String }

    static let mostSteps = 40
    static let pictureWidth: CGFloat = 1440
    /// Runs on scratch data go through the same motions and post nothing.
    static let dry = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] != nil

    /// Says what is being done, for the banner.
    var onStep: ((String) -> Void)?
    var onUsage: ((AssistantUsage) -> Void)?
    var trace: ((String) -> Void)?
    var hidden: Set<String> = []

    private let source = CGEventSource(stateID: .privateState)
    private var picture: ScreenPicture?
    private var armedAt = Date.distantFuture
    private var lastPosted = Date.distantPast
    private var pointer = CGPoint.zero

    static var isAllowed: Bool { dry || AXIsProcessTrusted() }

    /// Does the task. Returns what the model says it did.
    func run(task: String, apiKey: String, model: AssistantModel) async throws -> String {
        guard Self.isAllowed else { throw Stop.notAllowed }
        // The hand that pressed "허락" gets a moment to leave the mouse; only then does a touch mean "stop".
        let patience = Date().addingTimeInterval(8)
        while !Self.dry, ScreenEye.idle < 1, Date() < patience {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        armedAt = Date()
        defer { armedAt = .distantFuture }
        let first = try await look()
        var messages: [[String: Any]] = [["role": "user", "content": [
            ["type": "text", "text": "부탁받은 일: \(task)\n\n지금 화면은 아래와 같습니다 (\(first.width) × \(first.height))."], first.block,
        ] as [[String: Any]]]]
        for _ in 0..<Self.mostSteps {
            let call = AssistantAPI.Call(apiKey: apiKey, model: model, effort: "medium", system: AssistantPrompt.handsSystem,
                                         messages: messages, tools: AssistantPrompt.handsTools)
            let reply = try await AssistantAPI.send(call)
            onUsage?(reply.usage)
            try check()
            messages.append(["role": "assistant", "content": reply.replay])
            let calls = reply.toolCalls
            if calls.isEmpty {
                if reply.stopReason == "pause_turn" { continue }
                return reply.text.isEmpty ? "끝냄" : reply.text
            }
            messages.append(["role": "user", "content": try await results(for: calls)])
        }
        throw Stop.tooLong
    }

    /// Runs a turn's actions in order. After one that failed, none of the rest is run.
    func results(for calls: [AssistantMessage.ToolCall]) async throws -> [[String: Any]] {
        var results: [[String: Any]] = [], failed = false
        for call in calls {
            var result: [String: Any] = ["type": "tool_result", "tool_use_id": call.id]
            if let toolset = call.toolset { result["toolset_name"] = toolset }
            if failed {
                result["is_error"] = true
                result["content"] = "Not executed: an earlier computer action in this turn failed."
            } else {
                do {
                    guard !call.broken else { throw Refused(reason: "The arguments were not valid JSON.") }
                    result["content"] = try await perform(call.name, call.input)
                } catch let refused as Refused {
                    failed = true
                    result["is_error"] = true
                    result["content"] = refused.reason
                }
            }
            results.append(result)
        }
        return results
    }

    // MARK: The user comes first

    /// Throws when the user touched anything since we began, or something private has come up.
    private func check() throws {
        try Task.checkCancellation()
        if !Self.dry {
            let lastTouch = Date().addingTimeInterval(-ScreenEye.idle)
            if lastTouch > armedAt, lastTouch.timeIntervalSince(lastPosted) > 0.1 { throw Stop.touched }
            if StatusTicker.screenIsLocked { throw Stop.touched }
            if ScreenEye.isTypingSecret { throw Stop.secret }
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
            let guarded = ScreenEye.alwaysHidden.union(["com.apple.SecurityAgent", "com.apple.loginwindow", "com.apple.UserNotificationCenter", "com.apple.coreservices.uiagent", "com.apple.systempreferences"])
            if guarded.contains(front) { throw Stop.secret }
        }
    }

    /// Waits in small steps, so a touch is noticed at once.
    private func pause(_ seconds: Double) async throws {
        let end = Date().addingTimeInterval(Self.dry ? min(seconds, 0.02) : seconds)
        repeat {
            try check()
            try await Task.sleep(nanoseconds: UInt64(max(0.01, min(0.1, end.timeIntervalSinceNow)) * 1_000_000_000))
        } while Date() < end
    }

    private func look() async throws -> ScreenPicture {
        let taken = try await ScreenEye.look(width: Self.pictureWidth, hiding: hidden)
        picture = taken
        return taken
    }

    // MARK: Actions

    private func perform(_ name: String, _ input: [String: Any]) async throws -> [[String: Any]] {
        try check()
        let ok: [[String: Any]] = [["type": "text", "text": "OK"]]
        let flags = try modifiers(input["text"] as? String, unless: ["type", "key", "hold_key"].contains(name))
        switch name {
        case "screenshot":
            onStep?("화면 확인 중")
            try await pause(0.45)
            return [try await look().block]
        case "left_click", "right_click", "middle_click", "double_click", "triple_click":
            let point = try self.point(input["coordinate"]) ?? pointer
            try refuseOwnWindows(at: point)
            onStep?(name == "right_click" ? "오른쪽 클릭하는 중" : "클릭하는 중")
            let button: CGMouseButton = name == "right_click" ? .right : name == "middle_click" ? .center : .left
            try await click(point, button: button, times: name == "double_click" ? 2 : name == "triple_click" ? 3 : 1, flags: flags)
        case "left_click_drag":
            guard let from = try point(input["start_coordinate"]), let to = try point(input["coordinate"]) else { throw Refused(reason: "start_coordinate and coordinate are required.") }
            try refuseOwnWindows(at: from)
            onStep?("끌어서 옮기는 중")
            move(to: from)
            try await pause(0.08)
            mouse(.leftMouseDown, from, flags: flags)
            for step in 1...12 {
                let share = CGFloat(step) / 12
                mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share), flags: flags)
                try await pause(0.015)
            }
            mouse(.leftMouseUp, to, flags: flags)
        case "mouse_move":
            guard let to = try point(input["coordinate"]) else { throw Refused(reason: "coordinate is required.") }
            move(to: to)
        case "left_mouse_down":
            try refuseOwnWindows(at: pointer)
            mouse(.leftMouseDown, pointer)
        case "left_mouse_up":
            mouse(.leftMouseUp, pointer)
        case "cursor_position":
            let at = picture.map { CGPoint(x: (pointer.x - $0.bounds.minX) * CGFloat($0.width) / $0.bounds.width, y: (pointer.y - $0.bounds.minY) * CGFloat($0.height) / $0.bounds.height) } ?? pointer
            return [["type": "text", "text": "X=\(Int(at.x)), Y=\(Int(at.y))"]]
        case "scroll":
            onStep?("스크롤하는 중")
            if let at = try point(input["coordinate"]) { move(to: at) }
            let amount = Int32(min(30, max(1, (input["scroll_amount"] as? NSNumber)?.intValue ?? 3))) * 60
            let way = input["scroll_direction"] as? String ?? "down"
            let wheel = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                wheel1: way == "up" ? amount : way == "down" ? -amount : 0, wheel2: way == "left" ? amount : way == "right" ? -amount : 0, wheel3: 0)
            wheel?.flags = flags
            post(wheel, "scroll \(way) \(amount)")
        case "type":
            guard let text = input["text"] as? String else { throw Refused(reason: "text is required.") }
            onStep?("글자를 입력하는 중")
            try await type(text)
        case "key":
            guard let text = input["text"] as? String else { throw Refused(reason: "text is required.") }
            onStep?("\(text) 누르는 중")
            let (code, flags) = try Self.combination(text)
            for _ in 0..<min(100, max(1, (input["repeat"] as? NSNumber)?.intValue ?? 1)) {
                try check()
                key(code, down: true, flags: flags)
                key(code, down: false, flags: flags)
                try await pause(0.03)
            }
        case "hold_key":
            guard let text = input["text"] as? String else { throw Refused(reason: "text is required.") }
            let (code, flags) = try Self.combination(text)
            key(code, down: true, flags: flags)
            defer { key(code, down: false, flags: flags) }
            try await pause(min(5, (input["duration"] as? NSNumber)?.doubleValue ?? 1))
        case "wait":
            onStep?("기다리는 중")
            try await pause(min(10, (input["duration"] as? NSNumber)?.doubleValue ?? 1))
        default:
            throw Refused(reason: "\(name) is not available here.")
        }
        try await pause(0.12)
        return ok
    }

    /// From the last picture's pixels to the display's points.
    private func point(_ value: Any?) throws -> CGPoint? {
        guard let value else { return nil }
        guard let pair = value as? [NSNumber], pair.count == 2, let picture else { throw Refused(reason: "coordinate must be [x, y] in the last screenshot.") }
        let x = pair[0].doubleValue, y = pair[1].doubleValue
        guard x >= 0, y >= 0, x <= Double(picture.width), y <= Double(picture.height) else { throw Refused(reason: "coordinate is outside the screenshot (\(picture.width) × \(picture.height)).") }
        let bounds = picture.bounds
        return CGPoint(x: min(bounds.maxX - 1, bounds.minX + x * bounds.width / Double(picture.width)),
                       y: min(bounds.maxY - 1, bounds.minY + y * bounds.height / Double(picture.height)))
    }

    /// ATFM is not operated by its own assistant: its buttons are the user's way of saying yes.
    private func refuseOwnWindows(at point: CGPoint) throws {
        guard !Self.dry, let main = NSScreen.screens.first else { return }
        let number = NSWindow.windowNumber(at: NSPoint(x: point.x, y: main.frame.maxY - point.y), belowWindowWithWindowNumber: 0)
        if NSApp.windows.contains(where: { $0.windowNumber == number && !$0.ignoresMouseEvents }) {
            throw Refused(reason: "That spot belongs to ATFM itself, which must not be clicked.")
        }
    }

    // MARK: Events

    private func post(_ event: CGEvent?, _ what: String) {
        trace?(what)
        guard !Self.dry else { return }
        lastPosted = Date()
        event?.post(tap: .cgSessionEventTap)
    }

    private func mouse(_ type: CGEventType, _ point: CGPoint, button: CGMouseButton = .left, clicks: Int64 = 1, flags: CGEventFlags = []) {
        pointer = point
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: clicks)
        event?.flags = flags
        post(event, "\(Self.name(type)) \(Int(point.x)),\(Int(point.y))")
    }

    private static func name(_ type: CGEventType) -> String {
        switch type {
        case .mouseMoved: return "move"
        case .leftMouseDown: return "down"
        case .leftMouseUp: return "up"
        case .rightMouseDown: return "right down"
        case .rightMouseUp: return "right up"
        case .leftMouseDragged: return "drag"
        default: return "other button"
        }
    }

    private func move(to point: CGPoint) { mouse(.mouseMoved, point) }

    private func click(_ point: CGPoint, button: CGMouseButton, times: Int, flags: CGEventFlags) async throws {
        move(to: point)
        try await pause(0.06)
        let (down, up): (CGEventType, CGEventType) = button == .left ? (.leftMouseDown, .leftMouseUp) : button == .right ? (.rightMouseDown, .rightMouseUp) : (.otherMouseDown, .otherMouseUp)
        for count in 1...times {
            mouse(down, point, button: button, clicks: Int64(count), flags: flags)
            mouse(up, point, button: button, clicks: Int64(count), flags: flags)
            if count < times { try await pause(0.05) }
        }
    }

    private func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        event?.flags = flags
        post(event, "key \(code) \(down ? "down" : "up") flags \(flags.rawValue)")
    }

    /// Any script, whatever keyboard layout is on: the characters ride on the event itself.
    private func type(_ text: String) async throws {
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 {
                key(36, down: true, flags: [])
                key(36, down: false, flags: [])
                try await pause(0.03)
            }
            var rest = Substring(line)
            while !rest.isEmpty {
                try check()
                var units: [UniChar] = []
                while let next = rest.first, units.isEmpty || units.count + next.utf16.count <= 16 {
                    units += Array(next.utf16)
                    rest = rest.dropFirst()
                }
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    event?.flags = []
                    post(event, down ? "type \(units.count) units" : "type up")
                }
                try await pause(0.02)
            }
        }
    }

    private func modifiers(_ text: String?, unless skip: Bool) throws -> CGEventFlags {
        guard !skip, let text, !text.isEmpty else { return [] }
        var flags: CGEventFlags = []
        for word in text.lowercased().split(separator: "+") {
            guard let flag = Self.modifier(String(word)) else { throw Refused(reason: "Unknown modifier \(word).") }
            flags.insert(flag)
        }
        return flags
    }

    private static func modifier(_ word: String) -> CGEventFlags? {
        switch word {
        case "shift": return .maskShift
        case "ctrl", "control": return .maskControl
        case "alt", "option", "opt": return .maskAlternate
        case "super", "cmd", "command", "meta", "win": return .maskCommand
        default: return nil
        }
    }

    /// "ctrl+shift+Tab" → a key code and its modifiers. Names as in xdotool, which the model uses.
    static func combination(_ text: String) throws -> (CGKeyCode, CGEventFlags) {
        var words = text.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if text.hasSuffix("++") || text == "+" { words = words.filter { !$0.isEmpty } + ["plus"] }
        var flags: CGEventFlags = []
        guard let last = words.popLast() else { throw Refused(reason: "No key given.") }
        for word in words {
            guard let flag = modifier(word.lowercased()) else { throw Refused(reason: "Unknown modifier \(word).") }
            flags.insert(flag)
        }
        let name = last.lowercased()
        if let code = codes[name] { return (code, flags) }
        if let shifted = shiftedKeys[name], let code = codes[shifted] { return (code, flags.union(.maskShift)) }
        throw Refused(reason: "Unknown key \(last).")
    }

    private static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "equal": 24, "9": 25, "7": 26, "-": 27, "minus": 27, "8": 28, "0": 29, "]": 30,
        "bracketright": 30, "o": 31, "u": 32, "[": 33, "bracketleft": 33, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39,
        "apostrophe": 39, "k": 40, ";": 41, "semicolon": 41, "\\": 42, "backslash": 42, ",": 43, "comma": 43, "/": 44, "slash": 44, "n": 45, "m": 46,
        ".": 47, "period": 47, "tab": 48, "space": 49, " ": 49, "`": 50, "grave": 50, "backspace": 51, "escape": 53, "esc": 53,
        "delete": 117, "home": 115, "end": 119, "page_up": 116, "pageup": 116, "prior": 116, "page_down": 121, "pagedown": 121, "next": 121,
        "left": 123, "right": 124, "down": 125, "up": 126, "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]
    private static let shiftedKeys: [String: String] = [
        "plus": "=", "+": "=", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", "_": "-",
        "underscore": "-", "?": "/", "question": "/", ":": ";", "colon": ";", "\"": "'", "<": ",", ">": ".", "{": "[", "}": "]", "|": "\\", "~": "`",
    ]
}
