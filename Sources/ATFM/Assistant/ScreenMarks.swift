import AppKit
import SwiftUI

/// One thing pointed at on the screen: a ring around it and a few words beside it.
struct ScreenMark: Identifiable, Equatable {
    var id = UUID()
    /// What is pointed at, in global points (top left origin).
    var target: CGRect
    var label: String
    /// 1, 2, 3… when several are shown together.
    var number: Int
    /// The window it sat on when it was drawn; nil on the desktop.
    var window: HandsWindow?
    var bornAt = Date()

    var center: CGPoint { CGPoint(x: target.midX, y: target.midY) }
}

/// Where the ring and the words go. No drawing here, so it can be checked with numbers.
enum MarkLayout {
    enum Side: String { case above, below, right, left, over }
    struct Placed: Equatable {
        var ring: CGRect
        var label: CGRect
        var side: Side
    }

    static let gap: CGFloat = 8
    static let labelHeight: CGFloat = 26

    /// A little air around the thing; a spot without a size gets a ring a finger wide.
    static func ring(for target: CGRect) -> CGRect {
        let box = target.insetBy(dx: -6, dy: -6)
        let width = max(34, box.width), height = max(34, box.height)
        return CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)
    }

    /// The ring of a thing at the display's edge (a menu bar item, a Dock icon) is slid back inside, whole.
    static func ring(for target: CGRect, in bounds: CGRect) -> CGRect {
        var ring = ring(for: target)
        let room = bounds.insetBy(dx: 3, dy: 3)
        if ring.width <= room.width { ring.origin.x = min(max(ring.minX, room.minX), room.maxX - ring.width) }
        if ring.height <= room.height { ring.origin.y = min(max(ring.minY, room.minY), room.maxY - ring.height) }
        return ring
    }

    /// Room for the words as they are drawn: 11 pt at each end, the number's dot and its gap, and a little to
    /// spare — the words are never cut short.
    static func labelSize(_ text: String, numbered: Bool) -> CGSize {
        let font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        return CGSize(width: ceil(width) + 22 + 6 + (numbered ? 22 : 0), height: labelHeight)
    }

    /// The words go beside the ring — above it, else below, right, left — where they fit on the display and
    /// touch neither this ring nor anything already placed. They never lie on the thing they point at.
    static func place(target: CGRect, labelSize size: CGSize, in bounds: CGRect, avoiding taken: [CGRect]) -> Placed {
        let ring = ring(for: target, in: bounds)
        let room = bounds.insetBy(dx: 6, dy: 6)
        func slid(_ x: CGFloat) -> CGFloat { min(max(x, room.minX), max(room.minX, room.maxX - size.width)) }
        func slidY(_ y: CGFloat) -> CGFloat { min(max(y, room.minY), max(room.minY, room.maxY - size.height)) }
        let tries: [(Side, CGRect)] = [
            (.above, CGRect(x: slid(ring.midX - size.width / 2), y: ring.minY - gap - size.height, width: size.width, height: size.height)),
            (.below, CGRect(x: slid(ring.midX - size.width / 2), y: ring.maxY + gap, width: size.width, height: size.height)),
            (.right, CGRect(x: ring.maxX + gap, y: slidY(ring.midY - size.height / 2), width: size.width, height: size.height)),
            (.left, CGRect(x: ring.minX - gap - size.width, y: slidY(ring.midY - size.height / 2), width: size.width, height: size.height)),
        ]
        for (side, box) in tries where room.contains(box) && !box.intersects(ring) && !taken.contains(where: { $0.intersects(box) }) {
            return Placed(ring: ring, label: box, side: side)
        }
        // No room on any side (the thing fills the display): at its top edge, inside.
        return Placed(ring: ring, label: CGRect(x: slid(ring.midX - size.width / 2), y: slidY(ring.minY + gap), width: size.width, height: size.height), side: .over)
    }

    /// All of them at once: each one's ring is kept clear by the labels of the others.
    static func place(_ marks: [ScreenMark], in bounds: CGRect) -> [UUID: Placed] {
        var taken = marks.map { ring(for: $0.target, in: bounds) }, placed: [UUID: Placed] = [:]
        for (index, mark) in marks.enumerated() {
            var others = taken
            others.remove(at: index)
            let spot = place(target: mark.target, labelSize: labelSize(mark.label, numbered: marks.count > 1), in: bounds, avoiding: others)
            placed[mark.id] = spot
            taken.append(spot.label)
        }
        return placed
    }
}

/// What becomes of a mark as the screen goes on changing under it.
enum MarkFate: Equatable {
    case keep
    /// Its window moved: the mark goes with it.
    case move(dx: CGFloat, dy: CGFloat)
    case drop(String)

    static let life: TimeInterval = 45

    static func of(_ mark: ScreenMark, windows: [HandsWindow], now: Date = Date()) -> MarkFate {
        if now.timeIntervalSince(mark.bornAt) > life { return .drop("old") }
        guard let home = mark.window else {
            return HandsWindow.top(at: mark.center, in: windows) == nil ? .keep : .drop("covered")
        }
        guard let there = windows.first(where: { $0.id == home.id }) else { return .drop("window gone") }
        guard abs(there.frame.width - home.frame.width) <= 2, abs(there.frame.height - home.frame.height) <= 2 else { return .drop("window resized") }
        let dx = there.frame.minX - home.frame.minX, dy = there.frame.minY - home.frame.minY
        guard HandsWindow.top(at: CGPoint(x: mark.center.x + dx, y: mark.center.y + dy), in: windows)?.id == home.id else { return .drop("covered") }
        return abs(dx) > 0.5 || abs(dy) > 0.5 ? .move(dx: dx, dy: dy) : .keep
    }
}

/// Rings and a few words drawn over the screen, to show where something is instead of describing it. They take
/// no clicks and cover nothing that has to be pressed; a mark follows its window, and goes away when the window
/// closes, is covered or resized, when what is drawn there changes, when the user clicks the spot, or after
/// three quarters of a minute.
@MainActor
@Observable
final class ScreenMarks {
    static let shared = ScreenMarks()

    private(set) var marks: [ScreenMark] = []
    @ObservationIgnored var trace: ((String) -> Void)?
    @ObservationIgnored private var world: HandsWorld = SystemWorld.shared
    @ObservationIgnored private var hidden: Set<String> = []
    @ObservationIgnored private var panels: [CGDirectDisplayID: NSPanel] = [:]
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// What each display looked like when its marks were drawn (the tiny grey version).
    @ObservationIgnored private var prints: [UUID: [UInt8]] = [:]
    @ObservationIgnored private var clicks: Any?
    @ObservationIgnored private var screens: NSObjectProtocol?
    /// Made-up data and the checks draw nothing on a real screen.
    @ObservationIgnored var draws = !AssistantHands.dry

    func show(_ new: [ScreenMark], world: HandsWorld, hiding: Set<String>) {
        clear("replaced")
        guard !new.isEmpty else { return }
        self.world = world
        hidden = hiding
        marks = new
        trace?("marks shown \(new.count)")
        if draws {
            layPanels()
            clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
                let at = CGEvent(source: nil)?.location ?? .zero
                Task { @MainActor in self?.clicked(at) }
            }
            screens = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.clear("displays changed") }
            }
        }
        ticker = Task { [weak self] in
            var beat = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled else { return }
                beat += 1
                await self.tick(glance: beat % 3 == 0)
                if self.marks.isEmpty { return }
            }
        }
    }

    func clear(_ why: String) {
        ticker?.cancel()
        ticker = nil
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        if let screens { NotificationCenter.default.removeObserver(screens) }
        screens = nil
        prints = [:]
        guard !marks.isEmpty else { return }
        marks = []
        trace?("marks cleared (\(why))")
        for panel in panels.values { panel.orderOut(nil) }
        panels = [:]
    }

    /// The user pressed what was pointed at: that mark has done its work.
    func clicked(_ point: CGPoint) {
        let hit = marks.filter { MarkLayout.ring(for: $0.target).contains(point) }.map(\.id)
        guard !hit.isEmpty else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            self?.drop(hit, "clicked")
        }
    }

    /// One look at the Mac: marks move with their windows, and those whose thing is gone are taken away.
    func tick(glance: Bool) async {
        if world.isLocked || world.isTypingSecret || AssistantHands.guarded.contains(world.frontApp) { return clear("private") }
        let windows = world.windows()
        var gone: [(UUID, String)] = []
        for index in marks.indices {
            switch MarkFate.of(marks[index], windows: windows) {
            case .keep: break
            case .drop(let why): gone.append((marks[index].id, why))
            case .move(let dx, let dy):
                marks[index].target = marks[index].target.offsetBy(dx: dx, dy: dy)
                marks[index].window = windows.first { $0.id == marks[index].window?.id }
                prints[marks[index].id] = nil
            }
        }
        for (id, why) in gone { drop([id], why) }
        guard glance, !marks.isEmpty else { return }
        // What is drawn around the spot is no longer what was pointed at (scrolled away, another page).
        for display in world.displays {
            let here = marks.filter { display.bounds.contains($0.center) }
            guard !here.isEmpty, let now = await world.glance(display: display.id, hiding: hidden) else { continue }
            for mark in here where marks.contains(where: { $0.id == mark.id }) {
                guard let before = prints[mark.id] else { prints[mark.id] = now; continue }
                let share = ScreenEye.difference(before, now, aroundX: Double((mark.center.x - display.bounds.minX) / display.bounds.width),
                                                 y: Double((mark.center.y - display.bounds.minY) / display.bounds.height))
                if share > 0.6 { drop([mark.id], "changed") }
            }
        }
    }

    private func drop(_ ids: [UUID], _ why: String) {
        let before = marks.count
        marks.removeAll { ids.contains($0.id) }
        for id in ids { prints[id] = nil }
        guard marks.count != before else { return }
        trace?("mark dropped (\(why))")
        if marks.isEmpty { clear(why) }
    }

    private func layPanels() {
        for screen in NSScreen.screens {
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { continue }
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: MarksCanvas(model: self, bounds: CGDisplayBounds(id)))
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            panels[id] = panel
        }
    }
}

/// One display's share of the marks.
struct MarksCanvas: View {
    var model: ScreenMarks
    /// The display, in global points.
    var bounds: CGRect

    var body: some View {
        let here = model.marks.filter { bounds.intersects(MarkLayout.ring(for: $0.target)) }
        let placed = MarkLayout.place(here, in: bounds)
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(here) { mark in
                if let spot = placed[mark.id] {
                    MarkView(mark: mark, spot: spot, origin: bounds.origin, numbered: here.count > 1)
                        .transition(.opacity.combined(with: .scale(scale: 1.12)))
                }
            }
        }
        .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: model.marks)
        .allowsHitTesting(false)
    }
}

struct MarkView: View {
    var mark: ScreenMark
    var spot: MarkLayout.Placed
    var origin: CGPoint
    var numbered: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var pulse = false

    var body: some View {
        let ring = spot.ring.offsetBy(dx: -origin.x, dy: -origin.y), label = spot.label.offsetBy(dx: -origin.x, dy: -origin.y)
        let radius = min(11, ring.height / 2)
        ZStack(alignment: .topLeading) {
            // Light and dark lines together, so the ring shows on any page.
            RoundedRectangle(cornerRadius: radius + 2, style: .continuous)
                .stroke(Color.white.opacity(0.9), lineWidth: 1)
                .frame(width: ring.width + 5, height: ring.height + 5)
                .offset(x: ring.minX - 2.5, y: ring.minY - 2.5)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Theme.accent, lineWidth: 3)
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                .frame(width: ring.width, height: ring.height)
                .scaleEffect(pulse ? 1.07 : 1)
                .opacity(pulse ? 0.72 : 1)
                .offset(x: ring.minX, y: ring.minY)
            HStack(spacing: 6) {
                if numbered {
                    Text("\(mark.number)").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white)
                        .frame(width: 16, height: 16).background(Circle().fill(Theme.accent))
                }
                Text(mark.label).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 11)
            .frame(width: label.width, height: label.height)
            .background(Capsule().fill(Color.black.opacity(0.84)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
            .offset(x: label.minX, y: label.minY)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mark.label)
        .onAppear {
            guard !still else { return }
            withAnimation(.easeInOut(duration: 0.6).repeatCount(3, autoreverses: true)) { pulse = true }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_850_000_000)
                withAnimation(.easeOut(duration: 0.3)) { pulse = false }
            }
        }
    }
}

extension ScreenMarks {
    /// The last whole picture of the screen the model was given, and the Mac at that moment.
    typealias Shown = (picture: ScreenPicture, front: String, windows: [HandsWindow])

    /// Draws what the model pointed at (`marks` of point_at_screen, in pixels of the picture it last saw) — but
    /// only where the screen is still what the model saw: a ring around the wrong thing is worse than none.
    /// Returns what to tell the model.
    static func point(_ list: [[String: Any]]?, shown: Shown?, world: HandsWorld, hiding: Set<String>, board: ScreenMarks? = nil) -> (refused: Bool, words: String) {
        let board = board ?? .shared
        guard let shown else { return (true, "가장 최근에 받은 전체 화면 사진이 없거나 오래됨. 화면을 다시 본 뒤에 표시할 것") }
        guard let list, !list.isEmpty else { return (true, "marks가 비어 있음") }
        guard !world.isLocked, !world.isTypingSecret else { return (true, "지금은 화면에 표시하지 않음") }
        guard world.frontApp == shown.front else { return (true, "그 사진을 찍은 뒤로 앞에 있는 앱이 바뀌어서 표시하지 않음. 화면을 다시 보고 표시할 것") }
        let windows = world.windows(), scale = shown.picture.bounds.width / CGFloat(max(1, shown.picture.width))
        var marks: [ScreenMark] = []
        for (index, entry) in list.prefix(4).enumerated() {
            guard let x = (entry["x"] as? NSNumber)?.doubleValue, let y = (entry["y"] as? NSNumber)?.doubleValue, let center = shown.picture.point(x: x, y: y) else {
                return (true, "\(index + 1)번의 x, y가 사진(\(shown.picture.width) × \(shown.picture.height)) 밖임")
            }
            let label = (entry["label"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
            guard !label.isEmpty else { return (true, "\(index + 1)번에 label이 없음") }
            let window = HandsWindow.top(at: center, in: windows)
            guard HandsWindow.same(window, HandsWindow.top(at: center, in: shown.windows)) else {
                return (true, "\(index + 1)번 자리의 창이 사진을 찍은 뒤로 움직이거나 닫혀서 표시하지 않음. 화면을 다시 보고 표시할 것")
            }
            let width = min(shown.picture.bounds.width, CGFloat(max(0, (entry["width"] as? NSNumber)?.doubleValue ?? 0)) * scale)
            let height = min(shown.picture.bounds.height, CGFloat(max(0, (entry["height"] as? NSNumber)?.doubleValue ?? 0)) * scale)
            marks.append(ScreenMark(target: CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height),
                                    label: String(label.prefix(28)), number: index + 1, window: window))
        }
        board.show(marks, world: world, hiding: hiding)
        return (false, "화면에 \(marks.count)개 표시함. 같은 내용을 글로 길게 되풀이하지 말 것")
    }
}
