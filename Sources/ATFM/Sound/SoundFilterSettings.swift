import Foundation

/// What the sound filter does to everything the Mac plays. Every effect has its own switch, so they can be
/// mixed freely; the order in the chain is fixed (pitch → tone → band → distortion → echo → reverb → orbit).
struct SoundFilterSettings: Codable, Equatable {
    enum Room: String, Codable, CaseIterable {
        case smallRoom, largeRoom, hall, largeHall, cathedral, plate
        var label: String {
            switch self {
            case .smallRoom: "작은 방"
            case .largeRoom: "큰 방"
            case .hall: "홀"
            case .largeHall: "큰 홀"
            case .cathedral: "대성당"
            case .plate: "플레이트"
            }
        }
    }

    enum Band: String, Codable, CaseIterable {
        case muffled, underwater, phone, tinny
        var label: String {
            switch self {
            case .muffled: "옆방"
            case .underwater: "물속"
            case .phone: "전화기"
            case .tinny: "작은 스피커"
            }
        }
        /// (high-pass, low-pass) corner frequencies in Hz; nil = that side stays open.
        var corners: (highPass: Double?, lowPass: Double?) {
            switch self {
            case .muffled: (nil, 900)
            case .underwater: (nil, 380)
            case .phone: (400, 3200)
            case .tinny: (700, 7000)
            }
        }
    }

    enum Grit: String, Codable, CaseIterable {
        case brokenSpeaker, radio, bitCrush, overdrive, alien
        var label: String {
            switch self {
            case .brokenSpeaker: "고장난 스피커"
            case .radio: "무전기"
            case .bitCrush: "8비트"
            case .overdrive: "과부하"
            case .alien: "외계인"
            }
        }
    }

    var reverbOn = false
    var reverbRoom: Room = .largeHall
    var reverbMix: Double = 40          // 0…100 %

    var echoOn = false
    var echoTime: Double = 0.32         // seconds between repeats, 0.05…1.2
    var echoFeedback: Double = 40       // 0…85 %
    var echoMix: Double = 35            // 0…100 %

    var pitchOn = false
    var pitch: Double = 0               // semitones, −12…+12

    var toneOn = false
    var bass: Double = 0                // dB, −12…+12
    var treble: Double = 0              // dB, −12…+12

    var bandOn = false
    var band: Band = .muffled

    var gritOn = false
    var grit: Grit = .brokenSpeaker
    var gritMix: Double = 40            // 0…100 %

    var orbitOn = false
    var orbitSeconds: Double = 8        // one turn around the head, 3…20 s

    /// The pitch effect is the only one that delays the sound (≈ 85 ms), so the chain is built without it when unused.
    var needsPitch: Bool { pitchOn && abs(pitch) >= 0.05 }

    /// Effects that would actually change the sound (a switched-on effect at zero strength does nothing).
    var activeLabels: [String] {
        var labels: [String] = []
        if needsPitch { labels.append("피치") }
        if toneOn, abs(bass) >= 0.05 || abs(treble) >= 0.05 { labels.append("저음·고음") }
        if bandOn { labels.append(band.label) }
        if gritOn, gritMix >= 0.5 { labels.append("디스토션") }
        if echoOn, echoMix >= 0.5 { labels.append("에코") }
        if reverbOn, reverbMix >= 0.5 { labels.append("리버브") }
        if orbitOn { labels.append("8D 회전") }
        return labels
    }

    var isNeutral: Bool { activeLabels.isEmpty }

    /// Out-of-range numbers (an edited plist, an older version) are pulled back in.
    var clamped: SoundFilterSettings {
        var s = self
        func fit(_ value: Double, _ low: Double, _ high: Double, _ fallback: Double) -> Double {
            value.isFinite ? min(high, max(low, value)) : fallback
        }
        s.reverbMix = fit(reverbMix, 0, 100, 40)
        s.echoTime = fit(echoTime, 0.05, 1.2, 0.32)
        s.echoFeedback = fit(echoFeedback, 0, 85, 40)
        s.echoMix = fit(echoMix, 0, 100, 35)
        s.pitch = fit(pitch, -12, 12, 0)
        s.bass = fit(bass, -12, 12, 0)
        s.treble = fit(treble, -12, 12, 0)
        s.gritMix = fit(gritMix, 0, 100, 40)
        s.orbitSeconds = fit(orbitSeconds, 3, 20, 8)
        return s
    }

    // MARK: Presets

    struct Preset: Identifiable {
        let id: String
        let name: String
        let symbol: String
        let settings: SoundFilterSettings
    }

    private static func make(_ change: (inout SoundFilterSettings) -> Void) -> SoundFilterSettings {
        var s = SoundFilterSettings()
        change(&s)
        return s
    }

    static let presets: [Preset] = [
        Preset(id: "hall", name: "콘서트홀", symbol: "music.mic", settings: make { $0.reverbOn = true; $0.reverbRoom = .largeHall; $0.reverbMix = 42 }),
        Preset(id: "cathedral", name: "대성당", symbol: "building.columns", settings: make { $0.reverbOn = true; $0.reverbRoom = .cathedral; $0.reverbMix = 58 }),
        Preset(id: "cave", name: "동굴", symbol: "mountain.2", settings: make {
            $0.reverbOn = true; $0.reverbRoom = .cathedral; $0.reverbMix = 45
            $0.echoOn = true; $0.echoTime = 0.42; $0.echoFeedback = 45; $0.echoMix = 30
        }),
        Preset(id: "echo", name: "메아리", symbol: "dot.radiowaves.left.and.right", settings: make {
            $0.echoOn = true; $0.echoTime = 0.5; $0.echoFeedback = 52; $0.echoMix = 42
        }),
        Preset(id: "helium", name: "헬륨", symbol: "balloon", settings: make { $0.pitchOn = true; $0.pitch = 6 }),
        Preset(id: "giant", name: "거인", symbol: "figure.stand", settings: make { $0.pitchOn = true; $0.pitch = -6 }),
        Preset(id: "nextroom", name: "옆방", symbol: "door.left.hand.closed", settings: make {
            $0.bandOn = true; $0.band = .muffled
            $0.reverbOn = true; $0.reverbRoom = .largeRoom; $0.reverbMix = 22
        }),
        Preset(id: "underwater", name: "물속", symbol: "drop", settings: make {
            $0.bandOn = true; $0.band = .underwater
            $0.reverbOn = true; $0.reverbRoom = .hall; $0.reverbMix = 35
        }),
        Preset(id: "phone", name: "전화기", symbol: "phone", settings: make { $0.bandOn = true; $0.band = .phone }),
        Preset(id: "radio", name: "무전기", symbol: "antenna.radiowaves.left.and.right", settings: make {
            $0.bandOn = true; $0.band = .phone
            $0.gritOn = true; $0.grit = .radio; $0.gritMix = 45
        }),
        Preset(id: "lofi", name: "로파이", symbol: "recordingtape", settings: make {
            $0.toneOn = true; $0.bass = 4; $0.treble = -7
            $0.gritOn = true; $0.grit = .bitCrush; $0.gritMix = 14
            $0.reverbOn = true; $0.reverbRoom = .smallRoom; $0.reverbMix = 14
        }),
        Preset(id: "orbit", name: "8D", symbol: "arrow.triangle.2.circlepath", settings: make {
            $0.orbitOn = true; $0.orbitSeconds = 8
            $0.reverbOn = true; $0.reverbRoom = .hall; $0.reverbMix = 24
        }),
    ]

    /// What a fresh install starts with, so that flipping the switch is audible right away.
    static let initial = presets[0].settings

    /// The preset these settings equal, if any (so its chip can light up).
    var presetID: String? { Self.presets.first { $0.settings == self }?.id }
}
