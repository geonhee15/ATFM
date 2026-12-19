import AppKit
import ApplicationServices

/// Reads Finder through the Accessibility API: which file is at a point on the screen, and which files are
/// selected. Finder says so itself — every file it shows carries its address — so nothing is guessed from names,
/// no screen is captured and no script is sent. Needs the Accessibility permission. Safe to call off the main thread.
enum FinderLens {
    /// A file as Finder shows it. Frames are in the Accessibility API's coordinates: from the top left of the main display.
    struct Item {
        let url: URL
        /// The whole thing the mouse may be on: the row in a list, the icon in a grid.
        let frame: CGRect
        /// The name itself in a list (its letters and nothing else); the icon in a grid, where the name is the label under it.
        let name: CGRect
        /// A row of a list or a column, rather than an icon with its label below.
        let isRow: Bool
    }

    static let finderID = "com.apple.finder"
    /// Things that hold many files: looking inside one would find some other file's address.
    private static let holders: Set<String> = ["AXOutline", "AXList", "AXBrowser", "AXTable", "AXScrollArea", "AXSplitGroup", "AXWindow", "AXApplication", "AXToolbar", "AXSheet"]

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static var finderPID: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: finderID).first?.processIdentifier
    }

    /// The file under this point, when it is one of Finder's. `point` is in AppKit's screen coordinates.
    /// `evenIfCovered` asks Finder alone what it has there, whatever lies on top of it: for checks only.
    static func item(at point: CGPoint, evenIfCovered: Bool = false) -> Item? {
        guard let finder = finderPID, let top = NSScreen.screens.first?.frame.height else { return nil }
        guard evenIfCovered || finderIsUnder(CGPoint(x: point.x, y: top - point.y), finder: finder) else { return nil }
        let asked = evenIfCovered ? AXUIElementCreateApplication(finder) : AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(asked, 0.35)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(asked, Float(point.x), Float(top - point.y), &hit) == .success, let hit else { return nil }
        var owner: pid_t = 0
        AXUIElementGetPid(hit, &owner)
        guard owner == finder else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.35)
        return item(from: hit)
    }

    /// Whether the window under this point (counted from the top left, as the window server does) is Finder's, or
    /// the desktop. The window server knows without asking any app, so a browser or an editor under the pointer
    /// is never sent an accessibility question — which would make some of them switch their whole accessibility
    /// support on. Needs no permission: only who owns each window and where it is.
    static func finderIsUnder(_ point: CGPoint, finder: pid_t) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        for window in windows {                                    // front to back
            guard (window[kCGWindowLayer as String] as? Int) == 0,                                  // ordinary windows: panels, menus and the Dock float above them
                  let owner = window[kCGWindowOwnerPID as String] as? Int, owner != own,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let box = window[kCGWindowBounds as String] as? [String: Any], let rect = CGRect(dictionaryRepresentation: box as CFDictionary),
                  rect.contains(point) else { continue }
            return owner == Int(finder)
        }
        return true                                                // no window there at all: the desktop
    }

    /// From any part of a file's row or icon to the file: the element itself, or the nearest thing around it that
    /// holds exactly this one file.
    static func item(from element: AXUIElement) -> Item? {
        var current = element
        for _ in 0..<5 {
            let role = string(current, kAXRoleAttribute) ?? ""
            if holders.contains(role) { return nil }
            if let url = fileURL(current) { return describe(url, holder: current) }
            if role == "AXRow" || role == "AXCell" || role == "AXGroup" {
                // The desktop is a group too, with every icon in it: it knows which of them are selected, a single file's cell does not.
                if role == "AXGroup", has(current, "AXSelectedChildren") { return nil }
                if let (holder, url) = firstFile(in: current, depth: 3) { return describe(url, holder: holder) }
            }
            guard let parent = parent(of: current) else { return nil }
            current = parent
        }
        return nil
    }

    private static func describe(_ url: URL, holder: AXUIElement) -> Item? {
        guard let own = frame(of: holder) else { return nil }
        // In a list the name sits in a cell of a row; the row is what the mouse is on.
        var current = holder
        for _ in 0..<3 {
            guard let above = parent(of: current) else { break }
            let role = string(above, kAXRoleAttribute) ?? ""
            if role == "AXRow", let row = frame(of: above) { return Item(url: url, frame: row, name: own, isRow: true) }
            if holders.contains(role) { break }
            current = above
        }
        return Item(url: url, frame: own, name: own, isRow: own.width > own.height * 3)
    }

    /// The files selected in Finder's front window (or on the desktop when that is where the selection is).
    static func selection() -> [URL] {
        guard let finder = finderPID else { return [] }
        let app = AXUIElementCreateApplication(finder)
        AXUIElementSetMessagingTimeout(app, 0.6)
        var roots: [AXUIElement] = []
        if let focused = element(app, kAXFocusedWindowAttribute) { roots.append(focused) }
        roots += children(of: app).filter { string($0, kAXRoleAttribute) == "AXScrollArea" }       // the desktop
        for root in roots {
            let urls = selected(in: root, depth: 6)
            if !urls.isEmpty { return urls }
        }
        return []
    }

    private static func selected(in element: AXUIElement, depth: Int) -> [URL] {
        for attribute in ["AXSelectedChildren", "AXSelectedRows"] {
            guard let chosen = elements(element, attribute), !chosen.isEmpty else { continue }
            let urls = chosen.prefix(200).compactMap { fileURL($0) ?? firstFile(in: $0, depth: 3)?.1 }
            if !urls.isEmpty { return urls }
        }
        guard depth > 0 else { return [] }
        // Only what holds files is worth going into: a window's toolbar and sidebar are not.
        for child in children(of: element).prefix(12) {
            let role = string(child, kAXRoleAttribute) ?? ""
            guard ["AXSplitGroup", "AXScrollArea", "AXOutline", "AXList", "AXBrowser", "AXGroup"].contains(role) else { continue }
            let urls = selected(in: child, depth: depth - 1)
            if !urls.isEmpty { return urls }
        }
        return []
    }

    // MARK: Small readers

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func fileURL(_ element: AXUIElement) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXURL" as CFString, &value) == .success, let url = value as? URL, url.isFileURL else { return nil }
        return url
    }

    static func has(_ element: AXUIElement, _ attribute: String) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyAttributeNames(element, &names) == .success, let list = names as? [String] else { return false }
        return list.contains(attribute)
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? [AXUIElement]
    }

    static func parent(of element: AXUIElement) -> AXUIElement? { self.element(element, kAXParentAttribute) }

    static func children(of element: AXUIElement) -> [AXUIElement] { elements(element, kAXChildrenAttribute) ?? [] }

    static func frame(of element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &point)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return CGRect(origin: point, size: extent)
    }

    /// The first element at or below this one that is a file, looking through a few children at each level.
    static func firstFile(in element: AXUIElement, depth: Int) -> (AXUIElement, URL)? {
        if let url = fileURL(element) { return (element, url) }
        guard depth > 0 else { return nil }
        for child in children(of: element).prefix(16) {
            if let found = firstFile(in: child, depth: depth - 1) { return found }
        }
        return nil
    }
}
