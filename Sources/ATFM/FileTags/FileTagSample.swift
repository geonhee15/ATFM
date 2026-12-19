import Foundation

/// Made-up files with made-up marks, inside a scratch data folder only: for pictures and checks.
@MainActor
enum FileTagSample {
    @discardableResult
    static func fill(_ store: FileTagStore) -> [URL] {
        guard FileTagStore.scratch else { return [] }
        let folder = store.directory.appendingPathComponent("files", isDirectory: true)
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        func file(_ name: String) -> URL {
            let url = folder.appendingPathComponent(name)
            if !manager.fileExists(atPath: url.path) { manager.createFile(atPath: url.path, contents: Data("sample".utf8)) }
            return url
        }
        func directory(_ name: String) -> URL {
            let url = folder.appendingPathComponent(name, isDirectory: true)
            try? manager.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let today = Calendar.current.startOfDay(for: Date())
        func day(_ offset: Int) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: today) ?? today }
        let made: [(URL, MarkContent)] = [
            (file("영수증 11월.jpg"), MarkContent(tags: ["서류"], color: .orange)),
            (directory("참고 논문 모음"), MarkContent(tags: ["학교", "참고 자료"], kind: "참고")),
            (file("밴드 연습 녹음.m4a"), MarkContent(tags: ["음악"], note: "2절 기타 솔로 다시 듣기", status: .todo, due: day(1))),
            (file("계약서 스캔.pdf"), MarkContent(tags: ["중요", "서류"], kind: "계약서", color: .red, status: .done)),
            (directory("여행 사진 2026"), MarkContent(tags: ["여행", "사진"], note: "제주도 여행 원본. 고른 사진은 '보정' 폴더에 따로 있음", color: .green)),
            (file("기말 발표 자료.key"), MarkContent(tags: ["학교", "발표"], note: "22일 발표. 3장 그래프 다시 그리기, 마지막 장에 출처 넣기", kind: "과제", color: .blue, status: .doing, starred: true, due: day(3))),
        ]
        for (url, content) in made { store.apply(content, from: MarkContent(), to: [url]) }
        // One whose file is gone, to show how that looks.
        try? manager.removeItem(at: made[0].0)
        store.refreshLocations()
        // And one with nothing yet, for the editor's empty state.
        return made.map(\.0) + [file("새 문서.txt")]
    }
}
