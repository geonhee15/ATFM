import Foundation

enum Korean {
    /// "와" or "과" after a word, by how its last letter is read aloud: "Fable 5.2와" (이), "Fable 5.1과" (일).
    static func and(_ word: String) -> String {
        guard let last = word.unicodeScalars.last(where: { CharacterSet.alphanumerics.contains($0) }) else { return "와" }
        switch last.value {
        case 0xAC00...0xD7A3: return (last.value - 0xAC00) % 28 == 0 ? "와" : "과"
        case 0x30...0x39: return "2459".unicodeScalars.contains(last) ? "와" : "과"      // 영 일 이 삼 사 오 육 칠 팔 구
        default: return "lmnLMN".unicodeScalars.contains(last) ? "과" : "와"            // "Opus와", "Sonnet와", "Gemini와"
        }
    }
}
