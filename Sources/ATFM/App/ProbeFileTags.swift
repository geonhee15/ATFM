import AppKit

/// ATFM_PROBE_FILETAGS=1 (with ATFM_DEBUG_DATA_DIR): file tags on made-up files inside the scratch folder — a mark
/// is kept, follows its file through a rename, a move and a copy, is edited for several files at once, and goes
/// when nothing is left; tags are renamed, joined, recoloured and deleted; and where the card is put beside a
/// file. Nothing outside the scratch folder is read or written, and Finder is not asked anything.
extension Probe {
    @MainActor
    static func probeFileTags() {
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if ok { passed += 1 } else { failed += 1 }
            print("  \(ok ? "✓" : "✗") \(name)\(ok ? "" : " — " + detail())")
        }
        guard FileTagStore.scratch, let dataPath = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] else {
            print("file tags: needs ATFM_DEBUG_DATA_DIR (a scratch folder) — nothing was run")
            return
        }
        let manager = FileManager.default
        let directory = URL(fileURLWithPath: dataPath).appendingPathComponent("filetag-probe-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        let folder = directory.appendingPathComponent("files", isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        func file(_ name: String, in parent: URL? = nil) -> URL {
            let url = (parent ?? folder).appendingPathComponent(name)
            manager.createFile(atPath: url.path, contents: Data("sample".utf8))
            return url
        }
        func stamp(_ url: URL) -> UUID? { FileTagStore.readStamp(url.path) }

        print("file tags — giving and keeping")
        let store = FileTagStore(directory: directory)
        var changes = 0
        store.onChange = { changes += 1 }
        let report = file("보고서 초안.pdf")
        check("a file with nothing has no mark", store.find(at: report) == nil && stamp(report) == nil)
        var content = MarkContent(tags: ["학교", " #발표 ", "학교"], note: "  22일 발표  ", kind: " 과제 ", color: .blue, status: .doing, starred: true)
        store.apply(content, from: MarkContent(), to: [report])
        let first = store.find(at: report)
        check("saved: tags tidied and not doubled, note and kind trimmed", first?.tags == ["학교", "발표"] && first?.note == "22일 발표" && first?.kind == "과제", "\(String(describing: first?.tags)) \(String(describing: first?.note))")
        check("colour, status and ★ kept", first?.color == .blue && first?.status == .doing && first?.starred == true)
        check("the file carries the mark's id", stamp(report) == first?.id && first != nil)
        check("each new tag got a colour of its own", store.tags.count == 2 && store.color(of: "학교") != store.color(of: "발표") && store.color(of: "학교") != .gray)
        check("a change was announced", changes > 0)
        check("found again by its path alone, without the disk", store.peek(FileTagStore.key(report))?.id == first?.id)
        content = first!.content
        content.tags.append("HAKGYO")
        content.tags.append("학교")
        store.apply(content, from: first!.content, to: [report])
        check("the same tag is not added twice", store.find(at: report)?.tags == ["학교", "발표", "HAKGYO"], "\(store.find(at: report)?.tags ?? [])")
        let other = file("회의록.txt")
        store.apply(MarkContent(tags: ["hakgyo"]), from: MarkContent(), to: [other])
        check("a tag typed in other capitals is the one that exists", store.find(at: other)?.tags == ["HAKGYO"] && store.tags.count == 3, "\(store.find(at: other)?.tags ?? [])")

        print("file tags — following the file")
        let renamed = folder.appendingPathComponent("보고서 최종.pdf")
        try? manager.moveItem(at: report, to: renamed)
        let followed = store.find(at: renamed)
        check("renamed in Finder: the mark is found at the new name", followed?.id == first?.id && followed?.name == "보고서 최종.pdf", followed?.path ?? "nil")
        check("…and nothing is left at the old name", store.peek(FileTagStore.key(report)) == nil && store.marks.count == 2)
        let copy = folder.appendingPathComponent("보고서 최종 복사본.pdf")
        try? manager.copyItem(at: renamed, to: copy)
        let copied = store.find(at: copy)
        check("a copy gets a mark of its own, saying the same", copied != nil && copied?.id != first?.id && copied?.content == followed?.content && store.marks.count == 3, "\(store.marks.count) marks")
        check("…and its own id on the file", stamp(copy) == copied?.id && stamp(renamed) == first?.id)
        let archive = directory.appendingPathComponent("보관", isDirectory: true)
        try? manager.createDirectory(at: archive, withIntermediateDirectories: true)
        let moved = archive.appendingPathComponent("보고서 최종.pdf")
        try? manager.moveItem(at: renamed, to: moved)
        store.refreshLocations()
        check("moved to another folder while ATFM was not looking: found by its bookmark", store.mark(first!.id)?.path == FileTagStore.key(moved) && store.missing.isEmpty, store.mark(first!.id)?.path ?? "nil")
        try? manager.removeItem(at: copy)
        store.refreshLocations()
        check("deleted: listed as missing, not thrown away", store.missing == [copied!.id] && store.marks.count == 3)
        store.removeMissing()
        check("tidied on request", store.marks.count == 2 && store.missing.isEmpty)

        print("file tags — several at once")
        let a = file("사진 1.jpg"), b = file("사진 2.jpg"), c = file("사진 3.jpg")
        store.apply(MarkContent(tags: ["여행"], note: "첫째 날"), from: MarkContent(), to: [a])
        store.apply(MarkContent(tags: ["여행", "고른 것"], note: "둘째 날", color: .green), from: MarkContent(), to: [b])
        let shared = store.content(of: [a, b, c])
        check("what three files share: nothing, as one has nothing", shared.isBlank)
        let pair = store.content(of: [a, b])
        check("what two share: the tag both carry, and no note", pair.tags == ["여행"] && pair.note.isEmpty && pair.color == nil)
        var edited = pair
        edited.tags = ["제주"]
        edited.starred = true
        store.apply(edited, from: pair, to: [a, b, c])
        let ma = store.find(at: a), mb = store.find(at: b), mc = store.find(at: c)
        check("a tag swapped for all: 여행 off, 제주 on, each one's own tags stay", ma?.tags == ["제주"] && mb?.tags == ["고른 것", "제주"] && mc?.tags == ["제주"], "\(ma?.tags ?? []) \(mb?.tags ?? []) \(mc?.tags ?? [])")
        check("…their own notes and colours untouched, ★ on all", ma?.note == "첫째 날" && mb?.note == "둘째 날" && mb?.color == .green && mc?.starred == true && ma?.starred == true)
        check("a tag nothing carries any more is forgotten", !store.tags.contains { $0.name == "여행" })
        check("★ off for all when all have it", store.toggleStar([a, b, c]) == false && store.find(at: a)?.starred == false)
        check("★ on for all when one is without", { store.update(mc!.id) { $0.starred = true }; return store.toggleStar([a, c]) == true && store.find(at: a)?.starred == true }())

        print("file tags — taking away")
        store.apply(MarkContent(), from: store.find(at: c)!.content, to: [c])
        check("everything cleared from one file: the mark goes and so does the id on the file", store.find(at: c) == nil && stamp(c) == nil)
        let id = store.find(at: a)!.id
        store.remove(id)
        check("removed from the list: the file is as it was", store.find(at: a) == nil && stamp(a) == nil && manager.fileExists(atPath: a.path))

        print("file tags — tags")
        store.recolor("제주", .pink)
        check("recoloured", store.color(of: "제주") == .pink)
        store.rename("제주", to: "제주도")
        check("renamed everywhere, colour kept", store.find(at: b)?.tags == ["고른 것", "제주도"] && store.color(of: "제주도") == .pink, "\(store.find(at: b)?.tags ?? [])")
        store.rename("고른 것", to: "제주도")
        check("renamed onto one that exists: the two are joined", store.find(at: b)?.tags == ["제주도"] && !store.tags.contains { $0.name == "고른 것" }, "\(store.find(at: b)?.tags ?? [])")
        store.apply(MarkContent(tags: ["제주도"]), from: MarkContent(), to: [c])
        store.delete(tag: "제주도")
        check("deleted everywhere: a file with a note keeps its mark, one with only the tag loses it", store.find(at: b)?.note == "둘째 날" && store.find(at: b)?.tags.isEmpty == true && store.find(at: c) == nil)
        check("words tidied into a tag", FileTagStore.tidy("  ##과제\n제출 ") == "과제 제출" && FileTagStore.tidy(String(repeating: "가", count: 50)).count == 30)
        check("typed with commas and #: three tags", FileTagEditSession.split("과제, 급함 #수학") == ["과제", "급함", "수학"], "\(FileTagEditSession.split("과제, 급함 #수학"))")

        print("file tags — kept on disk")
        let kinds = store.kinds
        store.flush()
        let again = FileTagStore(directory: directory)
        check("read back the same: which files, what they say, the tags and their colours",
              again.marks.map(\.id) == store.marks.map(\.id) && again.marks.map(\.path) == store.marks.map(\.path) && again.marks.map(\.content) == store.marks.map(\.content)
              && again.marks.map(\.bookmark) == store.marks.map(\.bookmark) && again.tags == store.tags && again.kinds == kinds, "\(again.marks.count) vs \(store.marks.count)")
        let raw = (try? String(contentsOf: directory.appendingPathComponent("filetags.json"), encoding: .utf8)) ?? ""
        check("as plain JSON with the path and the tags readable", raw.contains("\"tags\"") && raw.contains("보고서 최종.pdf"))

        print("file tags — a day to be done by")
        let calendar = Calendar.current
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        func due(_ days: Int) -> (text: String, late: Bool) { MarkContent.dueLabel(calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: noon))!, now: noon) }
        check("today, in three days, two days ago", due(0).text == "오늘까지" && due(3).text == "D-3" && !due(3).late && due(-2).text == "D+2" && due(-2).late, "\(due(0).text) \(due(3).text) \(due(-2).text)")

        print("file tags — where the card goes")
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1080)
        let size = CGSize(width: 220, height: 70)
        // A list row 752 wide, its name 214 wide starting 60 in.
        let row = CGRect(x: 300, y: 600, width: 752, height: 20), name = CGRect(x: 360, y: 601, width: 214, height: 18)
        var origin = FileTagPlacement.origin(size: size, item: row, name: name, isRow: true, mouse: CGPoint(x: 420, y: 610), screen: screen)
        var card = CGRect(origin: origin, size: size)
        check("list: right after the name, level with the row, never on the name", card.minX >= name.maxX + 8 && !card.intersects(name) && abs(card.midY - row.midY) < 1, "\(card)")
        origin = FileTagPlacement.origin(size: size, item: row, name: name, isRow: true, mouse: CGPoint(x: 900, y: 610), screen: screen)
        card = CGRect(origin: origin, size: size)
        check("list, pointer far along the row: beside the pointer, not under it", card.minX >= 900 + 12 && !card.contains(CGPoint(x: 900, y: 610)), "\(card)")
        let edgeRow = CGRect(x: 1100, y: 600, width: 620, height: 20), edgeName = CGRect(x: 1160, y: 601, width: 480, height: 18)
        origin = FileTagPlacement.origin(size: size, item: edgeRow, name: edgeName, isRow: true, mouse: CGPoint(x: 1500, y: 610), screen: screen)
        card = CGRect(origin: origin, size: size)
        check("list at the right edge of the screen: under the row, on the screen, still not on the name", screen.contains(card) && !card.intersects(edgeName) && card.maxY <= edgeRow.minY, "\(card)")
        // An icon 64 square; its name is the label under it, wider than the icon.
        let icon = CGRect(x: 500, y: 500, width: 64, height: 64), label = CGRect(x: 470, y: 462, width: 124, height: 34)
        origin = FileTagPlacement.origin(size: size, item: icon, name: icon, isRow: false, mouse: CGPoint(x: 530, y: 530), screen: screen)
        card = CGRect(origin: origin, size: size)
        check("icons: to the right, clear of the icon and of the label under it", card.minX >= icon.maxX + 8 && !card.intersects(icon) && !card.intersects(label), "\(card)")
        let tall = CGSize(width: 220, height: 150)
        card = CGRect(origin: FileTagPlacement.origin(size: tall, item: icon, name: icon, isRow: false, mouse: CGPoint(x: 530, y: 530), screen: screen), size: tall)
        check("icons, a tall card: it grows upwards, never down beside the label", card.minY >= icon.minY && !card.intersects(label), "\(card)")
        let lastIcon = CGRect(x: 1650, y: 500, width: 64, height: 64), lastLabel = CGRect(x: 1620, y: 462, width: 124, height: 34)
        origin = FileTagPlacement.origin(size: size, item: lastIcon, name: lastIcon, isRow: false, mouse: CGPoint(x: 1680, y: 530), screen: screen)
        card = CGRect(origin: origin, size: size)
        check("icons at the right edge (the desktop): to the left instead", screen.contains(card) && card.maxX <= lastIcon.minX - 8 && !card.intersects(lastIcon) && !card.intersects(lastLabel), "\(card)")
        let flipped = FileTagPlacement.flipped(CGRect(x: 10, y: 100, width: 50, height: 20), top: 1080)
        check("Finder counts from the top of the screen, AppKit from the bottom", flipped == CGRect(x: 10, y: 960, width: 50, height: 20), "\(flipped)")

        print("file tags — where the disk may be asked")
        let home = NSHomeDirectory()
        check("Desktop, Documents, Downloads, iCloud and other disks are the guarded places",
              FileTagStore.guardedRoot(of: home + "/Desktop/a.txt") == home + "/Desktop" && FileTagStore.guardedRoot(of: home + "/Documents/x/y.txt") == home + "/Documents"
              && FileTagStore.guardedRoot(of: home + "/Library/Mobile Documents/com~apple~CloudDocs/a") == home + "/Library/Mobile Documents"
              && FileTagStore.guardedRoot(of: "/Volumes/USB/a.txt") == "/Volumes/USB" && FileTagStore.guardedRoot(of: home + "/Developer/a.swift") == nil
              && FileTagStore.guardedRoot(of: home + "/Desktopia/a") == nil)
        // A made-up file next to the scratch folder, not in it.
        let outside = URL(fileURLWithPath: dataPath).deletingLastPathComponent().appendingPathComponent("outside-\(Int(Date().timeIntervalSince1970)).txt")
        manager.createFile(atPath: outside.path, contents: Data("sample".utf8))
        let before = store.marks.count
        store.apply(MarkContent(tags: ["밖"], note: "밖에 있는 파일"), from: MarkContent(), to: [outside])
        check("a run on scratch data marks nothing outside its folder, even when handed such a file", store.marks.count == before && stamp(outside) == nil && store.find(at: outside) == nil)
        try? manager.removeItem(at: outside)
        print("  Accessibility permission for this process: \(FinderLens.isTrusted) (Finder was not asked anything)")

        print("file tags: \(passed) passed, \(failed) failed")
    }

    /// ATFM_PROBE_FILETAGS=finder: asks the real Finder where some of the files it is showing are, then asks what is
    /// at those very places, the way hovering does — and prints only how many came back right, by kind of view.
    /// No name and no path is printed, nothing is written anywhere, and the pointer is not moved.
    @MainActor
    static func probeFileTagsFinder() {
        guard FinderLens.isTrusted else { print("finder: no Accessibility permission for this process — nothing asked"); return }
        guard let finder = FinderLens.finderPID, let top = NSScreen.screens.first?.frame.height else { print("finder: not running"); return }
        let app = AXUIElementCreateApplication(finder)
        AXUIElementSetMessagingTimeout(app, 1)
        var found: [(kind: String, url: URL, frame: CGRect)] = []
        func walk(_ element: AXUIElement, depth: Int, kind: String) {
            guard depth < 12, found.count < 600 else { return }
            if let url = FinderLens.fileURL(element), let frame = FinderLens.frame(of: element) { found.append((kind, url, frame)); return }
            let role = FinderLens.string(element, kAXRoleAttribute) ?? ""
            var inside = kind
            if kind != "desktop" {
                if role == "AXOutline" { inside = "list" } else if role == "AXBrowser" { inside = "columns" } else if role == "AXList", kind == "window" { inside = "icons" }
            }
            for child in FinderLens.children(of: element).prefix(80) { walk(child, depth: depth + 1, kind: inside) }
        }
        for child in FinderLens.children(of: app) {
            let role = FinderLens.string(child, kAXRoleAttribute) ?? ""
            if role == "AXWindow" { walk(child, depth: 0, kind: "window") } else if role == "AXScrollArea" { walk(child, depth: 0, kind: "desktop") }
        }
        let screens = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: top - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
        print("finder — \(found.count) files on show (list \(found.filter { $0.kind == "list" }.count), icons \(found.filter { $0.kind == "icons" }.count), columns \(found.filter { $0.kind == "columns" }.count), desktop \(found.filter { $0.kind == "desktop" }.count), other \(found.filter { $0.kind == "window" }.count))")
        for kind in ["list", "icons", "columns", "desktop", "window"] {
            let all = found.filter { $0.kind == kind && $0.frame.width > 2 && $0.frame.height > 2 }
            guard !all.isEmpty else { continue }
            var right = 0, wrong = 0, nothing = 0, covered = 0, rows = 0, asked = 0
            var sizes: Set<String> = []
            var spent: TimeInterval = 0
            let step = max(1, all.count / 8)
            for index in stride(from: 0, to: all.count, by: step).prefix(8) {
                let (_, url, frame) = all[index]
                let center = CGPoint(x: frame.midX, y: frame.midY)
                guard screens.contains(where: { $0.contains(center) }) else { continue }
                // Under another app's window the pointer would not be asked about; here Finder alone is asked, to see what it answers.
                let hidden = !FinderLens.finderIsUnder(center, finder: finder)
                if hidden { covered += 1 }
                asked += 1
                let began = Date()
                let item = FinderLens.item(at: CGPoint(x: center.x, y: top - center.y), evenIfCovered: hidden)
                spent += Date().timeIntervalSince(began)
                guard let item else { nothing += 1; continue }
                if FileTagStore.key(item.url) == FileTagStore.key(url) { right += 1 } else { wrong += 1 }
                if item.isRow { rows += 1 }
                sizes.insert("\(item.isRow ? "row" : "icon") \(Int(item.frame.width))×\(Int(item.frame.height)), name \(Int(item.name.width))×\(Int(item.name.height))")
            }
            let each = asked > 0 ? String(format: "%.1f ms each", spent / Double(asked) * 1000) : "—"
            print("  \(kind): \(right) of \(asked) found at their own place · \(wrong) another file · \(nothing) nothing · \(covered) of them under another app's window (hovering would not ask; here Finder alone was asked) · \(each)")
            if !sizes.isEmpty { print("    as \(sizes.sorted().prefix(3).joined(separator: " | "))") }
        }
        let began = Date()
        let chosen = FinderLens.selection()
        print(String(format: "  chosen in Finder right now: %d (%.1f ms)", chosen.count, Date().timeIntervalSince(began) * 1000))
        let mouse = NSEvent.mouseLocation
        print("  under the pointer right now: \(FinderLens.finderIsUnder(CGPoint(x: mouse.x, y: top - mouse.y), finder: finder) ? "Finder or the desktop" : "another app") · a file there: \(FinderLens.item(at: mouse) != nil)")
    }
}
