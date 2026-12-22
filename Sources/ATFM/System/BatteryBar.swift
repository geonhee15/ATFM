import AppKit
import IOKit.ps
import Observation

/// "메뉴 막대 배터리": a battery of ATFM's own in the menu bar, with what is left as a number.
/// Nothing runs on a clock: macOS says when something about the power changed, and the picture is only drawn
/// again when it would come out different.
@MainActor
@Observable
final class BatteryBar: NSObject, NSMenuDelegate {
    private enum Keys {
        static let enabled = "batteryBarEnabled", style = "batteryBarStyle", colorful = "batteryBarColorful"
    }

    private(set) var isEnabled: Bool
    private(set) var style: BatteryStyle
    private(set) var colorful: Bool
    /// nil: this Mac has no battery (or nothing was read yet).
    private(set) var stats: BatteryStats?
    private(set) var lowPower = false

    /// Opens the 시스템 tab.
    @ObservationIgnored var openTab: () -> Void = {}
    @ObservationIgnored private var item: NSStatusItem?
    @ObservationIgnored private var drawn: BatteryLook?
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var appearance: NSKeyValueObservation?

    /// A run on scratch data keeps its settings to itself and stays out of the menu bar (unless its picture is asked for).
    @ObservationIgnored private let scratch: Bool
    @ObservationIgnored private let sample: (() -> BatteryStats?)
    @ObservationIgnored private let shot = ProcessInfo.processInfo.environment["ATFM_DEBUG_BATTERY_SHOT"]

    init(scratch: Bool = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] != nil, sample: (() -> BatteryStats?)? = nil) {
        self.scratch = scratch
        let made = ProcessInfo.processInfo.environment["ATFM_DEBUG_BATTERY"]
        self.sample = sample ?? { made.map(Self.madeUp) ?? BatteryProbe.sample() }
        let defaults = UserDefaults.standard
        isEnabled = scratch ? true : defaults.object(forKey: Keys.enabled) as? Bool ?? true
        style = scratch ? .inside : defaults.string(forKey: Keys.style).flatMap(BatteryStyle.init) ?? .inside
        colorful = scratch ? true : defaults.object(forKey: Keys.colorful) as? Bool ?? true
        super.init()
    }

    // MARK: Settings

    func start() {
        refresh()
        listen(isEnabled)
        if let shot { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in MainActor.assumeIsolated { self?.debugShot(to: shot) } } }
    }

    func setEnabled(_ on: Bool) {
        isEnabled = on
        save(on, Keys.enabled)
        listen(on)
        refresh()
    }

    func setStyle(_ new: BatteryStyle) {
        style = new
        save(new.rawValue, Keys.style)
        apply()
    }

    func setColorful(_ on: Bool) {
        colorful = on
        save(on, Keys.colorful)
        apply()
    }

    /// The item itself goes with the app: taking it out here would make AppKit forget its place.
    func shutdown() { listen(false) }

    private func save(_ value: Any, _ key: String) {
        if !scratch { UserDefaults.standard.set(value, forKey: key) }
    }

    // MARK: Reading

    /// What it would look like in `style` right now; nil without a battery.
    func look(_ style: BatteryStyle? = nil) -> BatteryLook? {
        stats.map { Self.look($0, lowPower: lowPower, style: style ?? self.style, colorful: colorful) }
    }

    nonisolated static func look(_ stats: BatteryStats, lowPower: Bool, style: BatteryStyle, colorful: Bool) -> BatteryLook {
        BatteryLook(percent: min(100, max(0, stats.percent)), power: stats.isCharging ? .charging : stats.onACPower ? .plugged : .battery,
                    lowPower: lowPower, style: style, colorful: colorful)
    }

    func refresh() {
        stats = sample()
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        apply()
    }

    private func listen(_ on: Bool) {
        guard on != (source != nil) else { return }
        guard on else {
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            source = nil
            for (center, observer) in observers { center.removeObserver(observer) }
            observers = []
            return
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let bar = Unmanaged<BatteryBar>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { bar.refresh() }
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        for (center, name) in [(NotificationCenter.default, Notification.Name.NSProcessInfoPowerStateDidChange),
                               (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)] {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            observers.append((center, observer))
        }
    }

    // MARK: The menu bar

    private func apply() {
        guard isEnabled, let look = look(), !scratch || shot != nil else {
            hide()
            return
        }
        let item = item ?? makeItem()
        if !item.isVisible { item.isVisible = true }
        guard let button = item.button else { return }
        let words = Self.words(look)
        button.toolTip = stats.map { "\(words)\n\($0.statusText)" } ?? words
        button.setAccessibilityLabel(words)
        guard look != drawn else { return }
        drawn = look
        button.image = BatteryGlyph.image(look)
    }

    nonisolated static func words(_ look: BatteryLook) -> String {
        "배터리 \(look.percent)%" + (look.power == .charging ? ", 충전 중" : look.power == .plugged ? ", 전원 연결됨" : "") + (look.lowPower ? ", 저전력 모드" : "")
    }

    private func makeItem() -> NSStatusItem {
        // Never placed before: next to Wi-Fi, where macOS keeps its own battery. After that the user's place counts.
        if !scratch, UserDefaults.standard.object(forKey: Place.key) == nil, let place = Place.native() {
            UserDefaults.standard.set(place, forKey: Place.key)
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if !scratch { item.autosaveName = Place.name }
        item.button?.imagePosition = .imageOnly
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        // The ink of the coloured battery is picked while drawing, so it has to be drawn again when the menu bar changes.
        appearance = item.button?.observe(\.effectiveAppearance) { button, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { button.needsDisplay = true } }
        }
        self.item = item
        return item
    }

    /// Hidden rather than removed. Either way AppKit throws the saved place away, so it is put back.
    private func hide() {
        guard let item, item.isVisible else { return }
        let place = UserDefaults.standard.object(forKey: Place.key)
        item.isVisible = false
        if !scratch, let place { UserDefaults.standard.set(place, forKey: Place.key) }
    }

    /// Back to where macOS's own battery stands. A place is only read when an item is made, so it is made again.
    func moveHome() {
        guard !scratch, let place = Place.native() else { return }
        appearance = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        drawn = nil
        UserDefaults.standard.set(place, forKey: Place.key)
        apply()
    }

    /// AppKit keeps the place of a menu bar item as a number that grows from right to left; macOS's own icons use the same scale.
    enum Place {
        static let name = "ATFM.battery"
        static let key = prefix + name
        private static let prefix = "NSStatusItem Preferred Position "

        /// nil: nothing to go by, and macOS picks the place.
        static func native() -> Double? {
            func saved(_ item: String, _ app: String) -> Double? {
                (CFPreferencesCopyAppValue((prefix + item) as CFString, app as CFString) as? NSNumber)?.doubleValue
            }
            return native(battery: saved("Battery", "com.apple.controlcenter"), wifi: saved("WiFi", "com.apple.controlcenter"),
                          input: saved("Item-0", "com.apple.TextInputMenuAgent"))
        }

        /// Where macOS's battery was dragged to, else just right of Wi-Fi, else just left of the input source.
        static func native(battery: Double?, wifi: Double?, input: Double?) -> Double? {
            battery ?? wifi.map { $0 - 1 } ?? input.map { $0 + 1 }
        }
    }

    // MARK: Its menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        menu.removeAllItems()
        func line(_ text: String) {
            let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        func button(_ title: String, _ action: Selector, _ symbol: String? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            menu.addItem(item)
        }
        if let stats {
            menu.addItem(.sectionHeader(title: "배터리 \(stats.percent)%"))
            line(stats.statusText)
            let details = [stats.temperatureC.map { "온도 " + Format.celsius($0) }, stats.cycleCount.map { "충전 사이클 \($0)회" }].compactMap { $0 }
            if !details.isEmpty { line(details.joined(separator: " · ")) }
            if lowPower { line("저전력 모드 켜짐") }
            menu.addItem(.separator())
        }
        button("시스템 탭 열기", #selector(menuOpenTab), "cpu")
        button("macOS 배터리 설정…", #selector(menuOpenSettings), "gearshape")
        menu.addItem(.separator())
        for style in BatteryStyle.allCases {
            let item = NSMenuItem(title: "모양: \(style.title)", action: #selector(menuPickStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.state = style == self.style ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        button("Wi-Fi 옆으로 옮기기", #selector(menuMoveHome), "wifi")
        button("메뉴 막대에서 숨기기", #selector(menuHide), "eye.slash")
    }

    @objc private func menuOpenTab() {
        // After the menu has gone, so the bubble gets the keyboard.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in MainActor.assumeIsolated { self?.openTab() } }
    }
    @objc private func menuOpenSettings() { open("x-apple.systempreferences:com.apple.Battery-Settings.extension") }
    @objc private func menuPickStyle(_ sender: NSMenuItem) {
        if let style = (sender.representedObject as? String).flatMap(BatteryStyle.init) { setStyle(style) }
    }
    @objc private func menuMoveHome() {
        // The item is made again, so its menu has to be gone first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in MainActor.assumeIsolated { self?.moveHome() } }
    }
    @objc private func menuHide() { setEnabled(false) }

    /// Where macOS's own battery icon is switched off. ATFM never changes it by itself.
    func openMenuBarSettings() { open("x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") }
    static var menuBarSettingsName: String {
        if #available(macOS 26, *) { return "메뉴 막대" }
        return "제어 센터"
    }

    private func open(_ address: String) {
        guard !scratch, let url = URL(string: address) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Debug

    /// "49" · "49,charging" · "100,plugged" · "none"
    nonisolated static func madeUp(_ text: String) -> BatteryStats? {
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let percent = parts.first.flatMap({ Int($0) }) else { return nil }
        let charging = parts.contains("charging"), plugged = charging || parts.contains("plugged")
        return BatteryStats(percent: percent, isCharging: charging, onACPower: plugged, minutesToEmpty: plugged ? nil : percent * 6,
                            minutesToFull: charging ? (100 - percent) * 2 : nil, temperatureC: 30.5, cycleCount: 120, healthPercent: 95)
    }

    /// The button as AppKit draws it (only ATFM's own item, nothing of the screen), on a light and on a dark menu bar.
    private func debugShot(to path: String) {
        guard let button = item?.button else { return NSLog("ATFM battery: no item") }
        NSLog("ATFM battery: item %.0f × %.0f, template %d", button.bounds.width, button.bounds.height, button.image?.isTemplate == true ? 1 : 0)
        for (name, suffix) in [(NSAppearance.Name.vibrantDark, "dark"), (.vibrantLight, "light")] {
            button.appearance = NSAppearance(named: name)
            guard let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { continue }
            button.cacheDisplay(in: button.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "-\(suffix).png"))
        }
        button.appearance = nil
        NSLog("ATFM battery: shot done")
    }
}
