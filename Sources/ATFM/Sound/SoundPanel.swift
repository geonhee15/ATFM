import AppKit
import CoreAudio
import Observation

struct SoundApp: Identifiable, Equatable {
    let id: String             // resolver group key (helpers fold into their app)
    let objectIDs: [AudioObjectID]
    let storageKey: String     // bundle ID or path, for remembering the level
    let name: String
    let bundlePath: String?
    let isPlaying: Bool
    var volume: Double         // 0…1, 1 = untouched
}

/// 사운드 tab: per-app volume (process taps), left/right output channel levels, master volume, and the
/// sound filter (effects on everything the Mac plays).
@MainActor
@Observable
final class SoundPanel {
    private(set) var apps: [SoundApp] = []
    private(set) var deviceName = ""
    private(set) var left: Double = 1
    private(set) var right: Double = 1
    private(set) var channelsAvailable = false
    private(set) var lastError: String?
    private(set) var isActive = false
    private(set) var supported: Bool

    /// Remembered per bundle ID so an app keeps its level across launches.
    @ObservationIgnored private var storedVolumes: [String: Double]
    @ObservationIgnored private var routes: [String: ProcessTapRoute] = [:]
    @ObservationIgnored private let resolver = ProcessIdentityResolver()
    @ObservationIgnored private var panAvailable = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var device = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var outputUID = ""
    @ObservationIgnored private var channelListener: AudioObjectPropertyListenerBlock?
    private static let volumesKey = "appVolumes"

    // Sound filter. The switch always starts off: a filter nobody asked for after a restart would be a surprise.
    private(set) var filterOn = false
    private(set) var filterSettings: SoundFilterSettings
    /// The filter is in the audio path right now (switched on, at least one effect active, and the tap is running).
    private(set) var filterRunning = false
    private(set) var filterError: String?
    /// Apps are playing, the filter is running, and yet only silence arrives: macOS is withholding the audio.
    private(set) var filterQuiet = false
    @ObservationIgnored private var filterStarted: Date?
    @ObservationIgnored private var filterHeard = false
    @ObservationIgnored private var filterRoute: ProcessTapRoute?
    /// What the filter's own tap takes right now.
    @ObservationIgnored private var filterTap: SoundFilterPlan.Tap = .none
    /// The plan the audio path was last brought in line with.
    @ObservationIgnored private var appliedPlan: SoundFilterPlan?
    private static let filterKey = "soundFilterSettings"

    /// Everything the Mac plays, or only the apps ticked in the card.
    private(set) var filterScope: SoundFilterScope
    /// The ticked apps, by bundle ID (or path), with the name to show while one is not running.
    private(set) var filterApps: [String: String]
    /// What the card offers to tick: apps making sound now, and the ticked ones.
    private(set) var filterCandidates: [SoundFilterCandidate] = []
    /// The apps Core Audio knew about at the last look.
    @ObservationIgnored private var known: [Scanned] = []
    @ObservationIgnored private var othersPlaying = false
    @ObservationIgnored private var processListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var processWork: DispatchWorkItem?
    @ObservationIgnored private var bundlePaths: [String: String?] = [:]
    private static let scopeKey = "soundFilterScope"
    private static let appsKey = "soundFilterApps"

    /// ATFM_DEBUG_FILTER_APPS="Music Box*,Video Player,Old Game*-": made-up apps instead of the real ones
    /// (`*` = ticked, `-` = not running, `~` = running but silent), with "고른 앱만" selected.
    private static let debugApps: [(name: String, chosen: Bool, running: Bool, playing: Bool)]? = {
        guard let text = ProcessInfo.processInfo.environment["ATFM_DEBUG_FILTER_APPS"] else { return nil }
        return text.split(separator: ",").map { raw in
            let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: "*-~ "))
            return (name, raw.contains("*"), !raw.contains("-"), !raw.contains("-") && !raw.contains("~"))
        }
    }()

    /// Debug runs (snapshots, sample data) never create audio taps: they would change what the Mac is playing.
    static let simulated: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["ATFM_SNAPSHOT"] != nil || env["ATFM_DEBUG_DATA_DIR"] != nil || env["ATFM_DEBUG_FILTER"] != nil
            || env["ATFM_DEBUG_NOTCH"] != nil || env["ATFM_DEBUG_NOTCH_PREVIEW"] != nil || env["ATFM_DEBUG_NOTCH_STILL"] != nil
            || env["ATFM_DEBUG_FILTER_APPS"] != nil
    }()

    init() {
        if #available(macOS 14.2, *) { supported = true } else { supported = false }
        storedVolumes = UserDefaults.standard.dictionary(forKey: Self.volumesKey) as? [String: Double] ?? [:]
        if let data = UserDefaults.standard.data(forKey: Self.filterKey),
           let stored = try? JSONDecoder().decode(SoundFilterSettings.self, from: data) {
            filterSettings = stored.clamped
        } else {
            filterSettings = SoundFilterSettings.initial
        }
        var scope = SoundFilterScope(rawValue: UserDefaults.standard.string(forKey: Self.scopeKey) ?? "") ?? .everything
        var chosen = UserDefaults.standard.dictionary(forKey: Self.appsKey) as? [String: String] ?? [:]
        if let fake = Self.debugApps {
            scope = .chosen
            chosen = [:]
            for (index, app) in fake.enumerated() where app.chosen { chosen["debug.\(index)"] = app.name }
        } else if Self.simulated {
            // A test run shows made-up data only: never the apps really picked.
            scope = .everything
            chosen = [:]
        }
        filterScope = scope
        filterApps = chosen
        // ATFM_DEBUG_FILTER=<preset id>|on|off: the card as it looks with the filter on (no tap is created).
        if let debug = ProcessInfo.processInfo.environment["ATFM_DEBUG_FILTER"] {
            if let preset = SoundFilterSettings.presets.first(where: { $0.id == debug }) { filterSettings = preset.settings }
            filterOn = debug != "off"
            filterRunning = filterOn && !filterSettings.isNeutral
        }
        if Self.debugApps != nil {
            refresh()
            if filterOn { syncFilter() }
        }
    }

    @ObservationIgnored private var bound = false

    /// First use of the tab: bind the output device and watch for device changes (keeps the HAL idle at launch).
    private func ensureBound() {
        guard !bound else { return }
        bound = true
        bindDevice()
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.outputDeviceChanged() } }
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
    }

    // MARK: Activity (poll only while the tab is visible)

    func setActive(_ active: Bool) {
        isActive = active
        timer?.invalidate()
        timer = nil
        guard active else { return }
        ensureBound()
        refresh()
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Apps

    /// An app Core Audio knows about, with the helper processes that play for it.
    private struct Scanned {
        let key: String
        /// Bundle ID or path, for remembering things about the app.
        let storageKey: String
        let name: String
        let bundlePath: String?
        var objectIDs: [AudioObjectID]
        var playing: Bool
    }

    /// Every app that has opened audio, helper processes (Chrome renderers, Spotify helpers…) folded into the app that owns them.
    private func scan() -> (apps: [Scanned], othersPlaying: Bool) {
        if let fake = Self.debugApps {
            let running = Array(fake.enumerated()).filter { $0.element.running }
            let apps = running.map {
                Scanned(key: "app:debug.\($0.offset)", storageKey: "debug.\($0.offset)", name: $0.element.name, bundlePath: nil,
                        objectIDs: [AudioObjectID(9000 + $0.offset)], playing: $0.element.playing)
            }
            return (apps, apps.contains { $0.playing })
        }
        let processes = AudioProcesses.list()
        let me = ProcessInfo.processInfo.processIdentifier
        var found: [String: Scanned] = [:]
        var order: [String] = []
        for process in processes where process.pid != me {
            let identity = resolver.identity(for: process.pid)
            if identity.bundleID == Bundle.main.bundleIdentifier { continue }
            let key = identity.groupKey
            if found[key] == nil {
                found[key] = Scanned(key: key, storageKey: identity.bundleID ?? identity.bundlePath ?? key, name: identity.name,
                                     bundlePath: identity.bundlePath, objectIDs: [], playing: false)
                order.append(key)
            }
            found[key]!.objectIDs.append(process.objectID)
            if process.isRunningOutput { found[key]!.playing = true }
        }
        return (order.compactMap { found[$0] }, processes.contains { $0.isRunningOutput && $0.pid != me })
    }

    func refresh() {
        let scanned = scan()
        known = scanned.apps
        othersPlaying = scanned.othersPlaying
        let present = Set(scanned.apps.map(\.key))
        var list: [SoundApp] = []
        for group in scanned.apps {
            let key = group.key
            let stored = storedVolumes[group.storageKey]
            let adjusted = routes[key] != nil || (stored ?? 1) < 1
            guard group.playing || adjusted else { continue }
            let volume = routes[key].map { Double($0.gain) } ?? stored ?? 1
            let app = SoundApp(id: key, objectIDs: group.objectIDs, storageKey: group.storageKey, name: group.name,
                               bundlePath: group.bundlePath, isPlaying: group.playing, volume: volume)
            list.append(app)
            if let route = routes[key], Set(route.objectIDs) != Set(group.objectIDs) {
                // New helper processes appeared (or old ones left): rebuild the tap so it covers all of them.
                route.stop()
                routes[key] = nil
                apply(volume: Double(route.gain), to: app)
                if routes[key] == nil { routesChanged() }      // could not be rebuilt: the filter takes the app back
            } else if routes[key] == nil, let stored, stored < 1, group.playing {
                apply(volume: stored, to: app)     // remembered level for an app that started playing again
            }
        }
        var dropped = false
        for key in routes.keys where !present.contains(key) {
            routes[key]?.stop()
            routes[key] = nil
            dropped = true
        }
        if dropped { routesChanged() }
        rebuildCandidates()
        // A ticked app started, quit or grew a helper process: the filter's tap has to follow.
        if filterOn, !filterSettings.isNeutral, filterError == nil, plan() != appliedPlan { syncFilter(rescan: false) }
        checkFilterInput(somethingPlaying: SoundFilterPlan.expectsInput(scope: filterScope, chosen: Set(filterApps.keys), apps: planApps,
                                                                       routed: routes.mapValues(\.objectIDs), othersPlaying: othersPlaying))
        apps = list.sorted { ($0.isPlaying ? 0 : 1, $0.name) < ($1.isPlaying ? 0 : 1, $1.name) }
        readChannels()
    }

    func setVolume(_ value: Double, for app: SoundApp) {
        let clamped = max(0, min(1, value))
        if let index = apps.firstIndex(where: { $0.id == app.id }) { apps[index].volume = clamped }
        if clamped >= 0.999 { storedVolumes[app.storageKey] = nil } else { storedVolumes[app.storageKey] = clamped }
        UserDefaults.standard.set(storedVolumes, forKey: Self.volumesKey)
        apply(volume: clamped, to: app)
    }

    private func apply(volume: Double, to app: SoundApp) {
        if volume >= 0.999 {
            guard let route = routes[app.id] else { return }
            route.stop()
            routes[app.id] = nil
            routesChanged()
            return
        }
        if let route = routes[app.id] {
            route.gain = Float(volume)
            return
        }
        guard !Self.simulated else { return }
        guard #available(macOS 14.2, *) else { lastError = "앱별 볼륨은 macOS 14.2 이상에서만 가능해요"; return }
        guard !outputUID.isEmpty else { lastError = "출력 장치를 찾지 못했어요"; return }
        do {
            routes[app.id] = try ProcessTapRoute(key: app.id, objectIDs: app.objectIDs, outputUID: outputUID, gain: Float(volume))
            lastError = nil
            routesChanged()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func resetAllVolumes() {
        for route in routes.values { route.stop() }
        routes = [:]
        storedVolumes = [:]
        UserDefaults.standard.set(storedVolumes, forKey: Self.volumesKey)
        for index in apps.indices { apps[index].volume = 1 }
        routesChanged()
    }

    /// Quitting: every tap goes, and the Mac sounds the way it did before.
    func stopAll() {
        for route in routes.values { route.stop() }
        routes = [:]
        stopFilter()
        watchProcesses(false)
    }

    // MARK: Sound filter

    func setFilter(on: Bool) {
        guard on != filterOn else { return }
        filterOn = on
        syncFilter()
    }

    func setFilterScope(_ scope: SoundFilterScope) {
        guard scope != filterScope else { return }
        filterScope = scope
        if !Self.simulated { UserDefaults.standard.set(scope.rawValue, forKey: Self.scopeKey) }
        refresh()
        if filterOn { syncFilter(rescan: false) }
    }

    /// Ticks or unticks an app for "고른 앱만".
    func setFilterApp(_ app: SoundFilterCandidate, chosen: Bool) {
        guard chosen != (filterApps[app.id] != nil) else { return }
        filterApps[app.id] = chosen ? app.name : nil
        if !Self.simulated { UserDefaults.standard.set(filterApps, forKey: Self.appsKey) }
        rebuildCandidates()
        if filterOn { syncFilter() }
    }

    private var planApps: [SoundFilterPlan.App] {
        known.map { SoundFilterPlan.App(key: $0.key, storageKey: $0.storageKey, objectIDs: $0.objectIDs, isPlaying: $0.playing) }
    }

    /// What the audio path should look like for the filter, given the apps known at the last look.
    private func plan() -> SoundFilterPlan {
        let own = Self.simulated ? nil : AudioProcesses.processObject(for: ProcessInfo.processInfo.processIdentifier)
        return SoundFilterPlan.make(scope: filterScope, chosen: Set(filterApps.keys), apps: planApps,
                                    routed: routes.mapValues(\.objectIDs), own: own ?? AudioObjectID(kAudioObjectUnknown))
    }

    /// The card's list: apps making sound now, apps with a volume of their own, and every ticked app (running or not).
    private func rebuildCandidates() {
        var list: [SoundFilterCandidate] = []
        var seen = Set<String>()
        for app in known where app.playing || filterApps[app.storageKey] != nil || routes[app.key] != nil {
            guard seen.insert(app.storageKey).inserted else { continue }
            list.append(SoundFilterCandidate(id: app.storageKey, name: app.name, bundlePath: app.bundlePath, isPlaying: app.playing,
                                             isRunning: true, isChosen: filterApps[app.storageKey] != nil))
        }
        for (key, name) in filterApps where !seen.contains(key) {
            list.append(SoundFilterCandidate(id: key, name: name, bundlePath: bundlePath(for: key), isPlaying: false, isRunning: false, isChosen: true))
        }
        list.sort { ($0.isRunning ? 0 : 1, $0.isPlaying ? 0 : 1, $0.name) < ($1.isRunning ? 0 : 1, $1.isPlaying ? 0 : 1, $1.name) }
        if list != filterCandidates { filterCandidates = list }
    }

    /// Where a remembered app lives, for its icon while it is not running.
    private func bundlePath(for storageKey: String) -> String? {
        if let cached = bundlePaths[storageKey] { return cached }
        let path: String? = storageKey.hasPrefix("/") ? storageKey
            : storageKey.contains(":") ? nil : NSWorkspace.shared.urlForApplication(withBundleIdentifier: storageKey)?.path
        bundlePaths[storageKey] = path
        return path
    }

    /// While the filter is limited to chosen apps, Core Audio says when an app opens or closes audio — so a ticked app
    /// that starts later, or grows another helper process, is covered without the tab being open. Nothing is polled.
    private func watchProcesses(_ wanted: Bool) {
        guard wanted != (processListener != nil) else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        if wanted {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.processesChanged() } }
            }
            let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
            guard status == noErr else { return Self.note("process list cannot be watched (\(status)): chosen apps are followed only while the tab is open") }
            processListener = block
        } else if let block = processListener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
            processListener = nil
            processWork?.cancel()
        }
    }

    /// Several processes come and go at once when an app starts: one look after things settle.
    private func processesChanged() {
        processWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.ensureBound()
                // A start that failed (a process that was just leaving, say) gets one more try per change, never a loop.
                if self.filterOn, self.filterError != nil { self.filterError = nil }
                self.refresh()
            }
        }
        processWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func setFilter(_ settings: SoundFilterSettings) {
        let settings = settings.clamped
        guard settings != filterSettings else { return }
        filterSettings = settings
        if !Self.simulated, let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.filterKey)
        }
        syncFilter()
    }

    func updateFilter(_ change: (inout SoundFilterSettings) -> Void) {
        var settings = filterSettings
        change(&settings)
        setFilter(settings)
    }

    /// An app that got a route of its own (or lost it) has to leave (or rejoin) what the filter taps.
    private func routesChanged() {
        if filterOn { syncFilter() }
    }

    /// Brings the audio path in line with the switch, the settings and the scope: one route for the filter itself
    /// (everything else the Mac plays, or the ticked apps mixed), plus the same effects on the routes of apps that
    /// have a volume of their own — every one of them, or only the ticked ones.
    private func syncFilter(rescan: Bool = true) {
        watchProcesses(filterOn && !filterSettings.isNeutral && filterScope == .chosen && !Self.simulated)
        guard filterOn, !filterSettings.isNeutral else {
            stopFilter()
            filterError = nil
            return
        }
        if rescan, filterScope == .chosen {
            let scanned = scan()
            known = scanned.apps
            othersPlaying = scanned.othersPlaying
            rebuildCandidates()
        }
        let plan = self.plan()
        guard !Self.simulated else {
            appliedPlan = plan
            filterRunning = plan.isActive
            return
        }
        guard #available(macOS 14.2, *) else { failFilter("사운드 필터는 macOS 14.2 이상에서만 가능해요"); return }
        ensureBound()
        guard device != kAudioObjectUnknown, !outputUID.isEmpty else { failFilter("출력 장치를 찾지 못했어요"); return }
        // ATFM's own output is what the listener hears; tapping it too would feed the filter its own result.
        if filterScope == .everything, AudioProcesses.processObject(for: ProcessInfo.processInfo.processIdentifier) == nil {
            failFilter("ATFM의 오디오 프로세스를 찾지 못했어요")
            return
        }
        let rate = AudioProcesses.sampleRate(of: device) ?? 48000
        let pitched = filterSettings.needsPitch

        func chain(replacing current: SoundFilterChain?) throws -> SoundFilterChain {
            if let current, current.pitched == pitched, current.sampleRate == rate {
                current.apply(filterSettings)
                return current
            }
            let fresh = try SoundFilterChain(sampleRate: rate, pitched: pitched)
            fresh.apply(filterSettings)
            return fresh
        }

        do {
            if plan.tap == .none {
                // Nothing for the filter's own tap to take: no ticked app is running, or their own routes cover them.
                if let route = filterRoute {
                    route.stop()
                    filterRoute = nil
                    Self.note("tap released: no chosen app to cover")
                }
                filterTap = .none
                filterStarted = nil
                filterQuiet = false
            } else if let route = filterRoute, plan.tap == filterTap, route.chain?.sampleRate == rate {
                let current = route.chain
                let next = try chain(replacing: current)
                if next !== current {
                    route.chain = next
                    retire(current)
                }
            } else {
                if let route = filterRoute {
                    route.stop()
                    filterRoute = nil
                }
                let fresh = try chain(replacing: nil)
                let covers: String
                switch plan.tap {
                case .everythingExcept(let excluded):
                    filterRoute = try ProcessTapRoute(everythingExcept: excluded, outputUID: outputUID, chain: fresh)
                    covers = "everything"
                case .only(let included):
                    filterRoute = try ProcessTapRoute(only: included, outputUID: outputUID, chain: fresh)
                    covers = "chosen-apps processes=\(included.count)"
                case .none:
                    covers = "nothing"
                }
                filterTap = plan.tap
                filterStarted = Date()
                filterHeard = false
                filterQuiet = false
                Self.note("start rate=\(Int(rate)) pitched=\(pitched ? 1 : 0) covers=\(covers) apps-with-own-route=\(routes.count) effects=\(filterSettings.activeLabels.joined(separator: "+"))")
            }
            for (key, route) in routes {
                let current = route.chain
                if plan.chained.contains(key) {
                    let next = try chain(replacing: current)
                    if next !== current {
                        route.chain = next
                        retire(current)
                    }
                } else if let current {
                    route.chain = nil           // an app that is not ticked keeps its volume and loses the effects
                    retire(current)
                }
            }
            appliedPlan = plan
            filterRunning = plan.isActive
            filterError = nil
        } catch {
            failFilter(error.localizedDescription)
        }
    }

    private func failFilter(_ message: String) {
        stopFilter()
        filterError = message
        Self.note("failed: \(message)")
    }

    private func stopFilter() {
        if let route = filterRoute {
            route.stop()
            if let chain = route.chain {
                Self.note("stop heard=\(chain.heardInput ? 1 : 0) dry-renders=\(chain.failures) queued=\(chain.queued) read-ahead=\(chain.starved)")
            }
            filterRoute = nil
        }
        filterStarted = nil
        filterQuiet = false
        filterTap = .none
        appliedPlan = nil
        for route in routes.values {
            guard let chain = route.chain else { continue }
            route.chain = nil
            retire(chain)
        }
        filterRunning = false
    }

    /// A chain taken out of a running route is kept for a moment: the audio thread may still be inside it,
    /// and must never be the one that frees it.
    private func retire(_ chain: SoundFilterChain?) {
        guard let chain else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { _ = chain.sampleRate }
    }

    /// Called with the process list while the tab is open: has the filter been given anything to work on?
    private func checkFilterInput(somethingPlaying: Bool) {
        guard let route = filterRoute, let started = filterStarted else { return }
        // A chain swapped in for the pitch effect starts fresh, so what was heard once stays heard.
        if !filterHeard, route.chain?.heardInput == true {
            filterHeard = true
            Self.note("input heard")
        }
        let quiet = !filterHeard && somethingPlaying && Date().timeIntervalSince(started) > 3
        if quiet, !filterQuiet { Self.note("no input after 3 s although something is playing") }
        if quiet != filterQuiet { filterQuiet = quiet }
    }

    /// Small trail next to the app data, for when the filter misbehaves (counts and states only).
    private static func note(_ text: String) {
        guard !simulated, let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let url = base.appendingPathComponent("ATFM/sound-filter.txt")
        let line = "\(Date()) \(text)\n"
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size < 64_000, let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// The output device changed its sample rate: effects are tuned to the rate, so they are rebuilt.
    private func sampleRateChanged(of changed: AudioObjectID) {
        guard changed == device, filterRunning else { return }
        syncFilter()
    }

    // MARK: Output device + left/right

    private func bindDevice() {
        guard let output = AudioProcesses.defaultOutputDevice() else { device = kAudioObjectUnknown; outputUID = ""; return }
        device = output.id
        outputUID = output.uid
        deviceName = output.name
        var leftAddress = channelAddress(1), rightAddress = channelAddress(2)
        let perChannel = AudioObjectHasProperty(device, &leftAddress) && AudioObjectHasProperty(device, &rightAddress)
        var panAddress = Self.panAddress, mainAddress = Self.mainVolumeAddress
        panAvailable = !perChannel && AudioObjectHasProperty(device, &panAddress) && AudioObjectHasProperty(device, &mainAddress)
        channelsAvailable = perChannel || panAvailable
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.readChannels() } }
        }
        channelListener = block
        if perChannel {
            AudioObjectAddPropertyListenerBlock(device, &leftAddress, DispatchQueue.main, block)
            AudioObjectAddPropertyListenerBlock(device, &rightAddress, DispatchQueue.main, block)
        } else if panAvailable {
            AudioObjectAddPropertyListenerBlock(device, &panAddress, DispatchQueue.main, block)
            AudioObjectAddPropertyListenerBlock(device, &mainAddress, DispatchQueue.main, block)
        }
        var rateAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let bound = device
        AudioObjectAddPropertyListenerBlock(device, &rateAddress, DispatchQueue.main) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.sampleRateChanged(of: bound) } }
        }
        readChannels()
    }

    private static let panAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStereoPan,
                                                               mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private static let mainVolumeAddress = AudioObjectPropertyAddress(mSelector: AudioObjectPropertySelector(0x766D_7663),   // 'vmvc'
                                                                      mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)

    private func readFloat(_ address: AudioObjectPropertyAddress) -> Double? {
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = address
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? Double(value) : nil
    }

    private func writeFloat(_ address: AudioObjectPropertyAddress, _ newValue: Double) -> Bool {
        var value = Float32(max(0, min(1, newValue)))
        var address = address
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    private func outputDeviceChanged() {
        // Routes are bound to the old device: rebuild them on the new one (refresh re-applies stored levels).
        for (_, route) in routes { route.stop() }
        routes = [:]
        if let route = filterRoute {
            route.stop()
            filterRoute = nil
        }
        filterTap = .none
        appliedPlan = nil
        bindDevice()
        refresh()
        if filterOn { syncFilter() }
    }

    private func channelAddress(_ channel: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: channel)
    }

    private func readChannels() {
        guard channelsAvailable, device != kAudioObjectUnknown else { return }
        if panAvailable {
            // Pan 0…1 (0.5 = centre) + main volume → what each side actually gets.
            guard let pan = readFloat(Self.panAddress), let main = readFloat(Self.mainVolumeAddress) else { return }
            left = main * min(1, 2 * (1 - pan))
            right = main * min(1, 2 * pan)
        } else {
            if let value = readFloat(channelAddress(1)) { left = value }
            if let value = readFloat(channelAddress(2)) { right = value }
        }
    }

    func setChannel(left newLeft: Double? = nil, right newRight: Double? = nil) {
        guard channelsAvailable, device != kAudioObjectUnknown else { return }
        let targetLeft = max(0, min(1, newLeft ?? left))
        let targetRight = max(0, min(1, newRight ?? right))
        if panAvailable {
            // Express (L, R) as main = louder side, pan = the quieter side's ratio.
            let main = max(targetLeft, targetRight)
            let pan: Double
            if main <= 0 { pan = 0.5 } else if targetLeft >= targetRight { pan = 0.5 * (targetRight / main) } else { pan = 1 - 0.5 * (targetLeft / main) }
            _ = writeFloat(Self.mainVolumeAddress, main)
            _ = writeFloat(Self.panAddress, pan)
            readChannels()
        } else {
            if newLeft != nil, writeFloat(channelAddress(1), targetLeft) { left = targetLeft }
            if newRight != nil, writeFloat(channelAddress(2), targetRight) { right = targetRight }
        }
    }

    func centerChannels() {
        let level = max(left, right)
        setChannel(left: level, right: level)
    }
}
