import AppKit

/// Opens an app, or a web address in an app, for the live bar — so that "open X" needs no typing into Spotlight
/// and none of the user's keys.
@MainActor
enum LiveOpen {
    struct App: Equatable {
        var url: URL
        var names: [String]
        var running = false
    }

    /// Lower case, letters and digits only: "Zen Browser" → "zenbrowser".
    nonisolated static func plain(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// How well a name that was asked for fits an app's name; 0 is not at all.
    nonisolated static func fit(_ asked: String, _ name: String) -> Int {
        let a = plain(asked), n = plain(name)
        guard !a.isEmpty, !n.isEmpty else { return 0 }
        if a == n { return 4 }
        // "zen" for "Zen Browser", "google chrome" for "Chrome".
        if min(a.count, n.count) >= 2, n.hasPrefix(a) || a.hasPrefix(n) { return 3 }
        if min(a.count, n.count) >= 3, n.contains(a) || a.contains(n) { return 2 }
        return 0
    }

    /// The app meant by a name: the best fit, a running one before one that is not, a short name before a long one.
    nonisolated static func pick(_ asked: String, from apps: [App]) -> App? {
        var best: (app: App, fit: Int, length: Int)?
        for app in apps {
            for name in app.names {
                let fit = fit(asked, name)
                guard fit > 0 else { continue }
                let length = plain(name).count
                if let now = best {
                    let better = fit != now.fit ? fit > now.fit : app.running != now.app.running ? app.running : length < now.length
                    if better { best = (app, fit, length) }
                } else {
                    best = (app, fit, length)
                }
            }
        }
        return best?.app
    }

    /// A web address as it may be opened: http or https only. "docs.new" becomes "https://docs.new".
    nonisolated static func web(_ address: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.contains("://") {
            guard text.contains("."), !text.hasPrefix("/"), !text.hasPrefix("~") else { return nil }
            text = "https://" + text
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// The apps on this Mac: the ones that are running, and the ones in the usual folders.
    static func apps() -> [App] {
        var found: [String: App] = [:]
        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            guard let url = running.bundleURL else { continue }
            var names = [url.deletingPathExtension().lastPathComponent]
            if let name = running.localizedName { names.append(name) }
            found[url.path] = App(url: url, names: names, running: true)
        }
        let manager = FileManager.default
        func add(_ url: URL) {
            guard url.pathExtension == "app", found[url.path] == nil else { return }
            var names = [url.deletingPathExtension().lastPathComponent]
            let shown = manager.displayName(atPath: url.path)
            names.append(shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown)
            found[url.path] = App(url: url, names: names)
        }
        let home = manager.homeDirectoryForCurrentUser.path
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "\(home)/Applications", "/System/Library/CoreServices/Applications"] {
            for item in (try? manager.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] {
                if item.pathExtension == "app" {
                    add(item)
                } else if item.hasDirectoryPath {            // one folder down: /Applications/Utilities, a suite's own folder
                    for inner in (try? manager.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] { add(inner) }
                }
            }
        }
        add(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        return Array(found.values)
    }

    static func find(_ asked: String) -> App? {
        let all = apps()
        if let app = pick(asked, from: all) { return app }
        // "젠 브라우저", "메모 앱": the kind of thing it is, said along with its name.
        var bare = asked
        for extra in ["browser", "브라우저", "application", "app", "앱", "어플", "프로그램"] { bare = bare.replacingOccurrences(of: extra, with: "", options: .caseInsensitive) }
        return plain(bare).isEmpty || plain(bare) == plain(asked) ? nil : pick(bare, from: all)
    }

    /// Opens the app, the address in the app, or the address in the default browser. Says in words what happened.
    static func open(app asked: String?, url address: String?, background: Bool) async -> (ok: Bool, words: String, pid: pid_t?) {
        var target: URL?
        if let address, !address.isEmpty {
            guard let parsed = web(address) else { return (false, "url은 http나 https로 시작하는 웹 주소여야 함", nil) }
            target = parsed
        }
        var app: App?
        if let asked, !asked.isEmpty {
            guard let found = find(asked) else {
                return (false, "\"\(asked)\"라는 앱을 이 맥에서 찾지 못함. 앱의 정확한 이름(영어 이름)으로 한 번만 다시 불러 보고, 그래도 없으면 없다고 말할 것", nil)
            }
            app = found
        }
        guard app != nil || target != nil else { return (false, "app이나 url 가운데 하나는 있어야 함", nil) }
        let name = app?.names.last ?? "기본 브라우저"
        let what = target.map { "\(name)에서 \($0.absoluteString)" } ?? name
        // A run on made-up data opens nothing.
        guard !AssistantCenter.scratch else { return (true, "\(what) 열었음 (연습)", nil) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !background
        do {
            let running: NSRunningApplication
            if let app, let target {
                running = try await NSWorkspace.shared.open([target], withApplicationAt: app.url, configuration: configuration)
            } else if let app {
                running = try await NSWorkspace.shared.openApplication(at: app.url, configuration: configuration)
            } else if let target {
                running = try await NSWorkspace.shared.open(target, configuration: configuration)
            } else {
                return (false, "열 것이 없음", nil)
            }
            // A cold start takes a moment before there is a window to look at.
            let limit = Date().addingTimeInterval(5)
            while !running.isFinishedLaunching, Date() < limit { try? await Task.sleep(nanoseconds: 100_000_000) }
            try? await Task.sleep(nanoseconds: 400_000_000)
            return (true, "\(what) 열었음" + (background ? " (뒤에서, 앞으로 가져오지 않음)" : ""), running.processIdentifier)
        } catch {
            return (false, "열지 못함: \(error.localizedDescription)", nil)
        }
    }
}
