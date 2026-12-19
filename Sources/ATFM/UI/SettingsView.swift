import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @Bindable var vm: ClipboardViewModel
    var appState: AppState
    var hotkeys: ToolHotkeys
    @AppStorage(SettingsKey.maxItems) private var maxItems = 2000
    @AppStorage(SettingsKey.moveDuplicatesToTop) private var moveDuplicatesToTop = true
    @AppStorage(SettingsKey.captureImages) private var captureImages = true
    @AppStorage(SettingsKey.captureFiles) private var captureFiles = true
    @AppStorage("tabHoverOpens") private var tabHoverOpens = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sectionTitle("기록")
                historyCard
                sectionTitle("명령 팔레트")
                paletteCard
                sectionTitle("일반")
                generalCard
                sectionTitle("정보")
                infoCard
            }
            .padding(.bottom, 6)
        }
        .padding(.horizontal, 20)
        .onChange(of: maxItems) { _, _ in vm.trimToLimit() }
        .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
    }

    // MARK: Cards

    private var historyCard: some View {
        VStack(spacing: 0) {
            maxItemsRow
            rowDivider
            toggleRow("같은 내용은 맨 위로", "이미 있던 내용을 다시 복사하면 시간만 갱신", $moveDuplicatesToTop)
            rowDivider
            toggleRow("이미지 저장", "복사한 이미지도 기록에 남깁니다", $captureImages)
            rowDivider
            toggleRow("파일 복사 저장", "Finder에서 복사한 파일 경로를 기록", $captureFiles)
        }
        .card()
    }

    private var paletteCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HotkeyRow(action: .palette, hotkeys: hotkeys)
            if let message = hotkeys.message, hotkeys.recording == nil {
                Text(message).font(.system(size: 10.5)).foregroundStyle(.orange).padding(.horizontal, 14).padding(.bottom, 8)
            }
            rowDivider
            SettingsRow(title: "어디서든 한 줄로", subtitle: "탭 · 동작 · 클립보드 · 메모 · 할 일 찾기. 예: 타이머 25분, 12*3, ㅋㄹㅂㄷ") {
                Button("열기") { appState.openPalette?() }
                    .controlSize(.small)
            }
        }
        .card()
    }

    private var generalCard: some View {
        VStack(spacing: 0) {
            themeRow
            rowDivider
            glassRow
            rowDivider
            launchAtLoginRow
            rowDivider
            bubbleSizeRow
            rowDivider
            toggleRow("묶음에 올리면 바로 펼치기", "탭 줄의 묶음 이름에 마우스를 올리면 그 묶음의 탭을 보여 줍니다. 끄면 눌러야 펼쳐집니다", $tabHoverOpens)
            rowDivider
            dataFolderRow
        }
        .card()
    }

    private var themeRow: some View {
        SettingsRow(title: "테마", subtitle: ThemeManager.shared.current.subtitle + " · 말풍선과 미니 플레이어에 적용") {
            Picker("", selection: Binding(get: { ThemeManager.shared.current }, set: { ThemeManager.shared.set($0) })) {
                ForEach(AppTheme.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 118)
        }
    }

    private var glassRow: some View {
        let glass = GlassSettings.shared
        let subtitle: String
        if !GlassSettings.isAvailable {
            subtitle = "macOS 26부터 쓸 수 있어요. 지금은 기존 재질로 보여요"
        } else if glass.reducesTransparency {
            subtitle = "손쉬운 사용의 \u{201C}투명도 줄이기\u{201D}가 켜져 있어 기존 재질로 보여요"
        } else {
            subtitle = "말풍선 · 미니 플레이어 · 카드에 Liquid Glass. 맑게는 뒤가 그대로 비치고, 보통 · 진하게는 부옇게 비침"
        }
        return SettingsRow(title: "유리 재질", subtitle: subtitle) {
            Picker("", selection: Binding(get: { glass.level }, set: { glass.level = $0 })) {
                ForEach(GlassLevel.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 118)
            .disabled(!GlassSettings.isAvailable)
        }
    }

    private var bubbleSizeRow: some View {
        SettingsRow(title: "말풍선 크기", subtitle: "가장자리나 오른쪽 아래 모서리를 드래그해서 조절해요") {
            Button("기본값으로") { appState.resetBubbleSize?() }
                .controlSize(.small)
        }
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 22, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.accent.opacity(0.14)))
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ATFM · Additional Things For Mac")
                        .font(.system(size: 13, weight: .semibold))
                    Text("v\(appVersion) · Swift · AppKit + SwiftUI · macOS 14+")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                aboutLine("개발자", "geonhee15 (Geonhee Kim)")
                aboutLine("소개", "맥에 있었으면 했던 기능들을 메뉴 막대 앱 하나에 모으는 개인 프로젝트")
                aboutLine("소스", "github.com/geonhee15/ATFM · 오픈 소스")
                aboutLine("만든 도구", madeWith)
                aboutLine("쓰는 것", "yt-dlp · ffmpeg · LRCLIB · Gemini API · Claude API · KDE Connect · Free Dictionary API · Cloudflare 속도 측정 · IP Webcam · SQLite")
            }
            HStack(spacing: 8) {
                Button { open("https://github.com/geonhee15/ATFM") } label: { Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right") }
                Button { open("https://github.com/geonhee15/ATFM/issues/new") } label: { Label("피드백 남기기", systemImage: "exclamationmark.bubble") }
                Button { open("https://github.com/geonhee15") } label: { Label("개발자 프로필", systemImage: "person.crop.circle") }
                Spacer()
            }
            .controlSize(.small)
            Text("© 2026 geonhee15")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
    }

    private func aboutLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
            Text(value).font(.system(size: 11)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func open(_ url: String) {
        if let link = URL(string: url) { NSWorkspace.shared.open(link) }
    }

    // MARK: Rows

    private var maxItemsRow: some View {
        SettingsRow(title: "최대 보관 개수", subtitle: "넘치면 오래된 항목부터 지워집니다") {
            maxItemsPicker
        }
    }

    private static let maxItemOptions: [Int] = [500, 1000, 2000, 5000, 10000]

    private var maxItemsPicker: some View {
        Picker("", selection: $maxItems) {
            ForEach(Self.maxItemOptions, id: \.self) { (n: Int) in
                Text(n.formatted() + "개").tag(n)
            }
        }
        .labelsHidden()
        .controlSize(.small)
        .frame(width: 104)
    }

    private var launchAtLoginRow: some View {
        SettingsRow(
            title: "로그인 시 자동 실행",
            subtitle: launchError ?? "메뉴 막대에 조용히 대기합니다",
            subtitleIsError: launchError != nil
        ) {
            switchToggle($launchAtLogin)
        }
    }

    private var dataFolderRow: some View {
        SettingsRow(title: "데이터 폴더", subtitle: dataSummary) {
            Button("열기") {
                NSWorkspace.shared.activateFileViewerSelecting([vm.store.databaseURL])
            }
            .controlSize(.small)
        }
    }

    private func toggleRow(_ title: String, _ subtitle: String, _ binding: Binding<Bool>) -> some View {
        SettingsRow(title: title, subtitle: subtitle) {
            switchToggle(binding)
        }
    }

    private func switchToggle(_ binding: Binding<Bool>) -> some View {
        Toggle("", isOn: binding)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }

    private var rowDivider: some View {
        Divider().padding(.horizontal, 12)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 2)
    }

    // MARK: Helpers

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    /// "Claude Fable 5.1, Fable 5.2와 함께 개발": every model that worked on ATFM, as the build wrote them down (VERSION).
    private var madeWith: String {
        let written = (Bundle.main.infoDictionary?["ATFMModels"] as? String ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("__") }
        let models = written.isEmpty ? ["Fable 5.1", "Fable 5.2"] : written
        return "Claude " + models.joined(separator: ", ") + Korean.and(models[models.count - 1]) + " 함께 개발"
    }

    private var dataSummary: String {
        let size = ByteCountFormatter.string(fromByteCount: vm.store.databaseSizeBytes, countStyle: .file)
        return "\(vm.items.count)개 항목 · \(size)"
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let current = SMAppService.mainApp.status == .enabled
        guard enabled != current else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchError = nil
        } catch {
            launchError = "설정 실패: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    var subtitle: String?
    var subtitleIsError = false
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(subtitleIsError ? Color.red : Color.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
