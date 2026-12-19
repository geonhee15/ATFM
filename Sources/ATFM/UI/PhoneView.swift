import SwiftUI

/// "폰 연결": the phone's notifications and calls on this Mac, and what to do on the phone to get them here.
struct PhoneView: View {
    @Bindable var center: PhoneCenter
    @State private var address = ""
    @State private var addressNote: String?
    @State private var copied = false
    @State private var showsMore = false
    @State private var unpairing: PhoneDevice?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 10) {
            header
            ScrollView {
                VStack(spacing: 10) {
                    mainCard
                    if center.isMuted { networkCard }
                    if let trouble = center.trouble { troubleCard(trouble) }
                    if center.isOn {
                        if center.paired.isEmpty { setupCard } else if center.isLooking { foundCard }
                        if let call = center.calls.current { callCard(call) }
                        if !center.paired.isEmpty { noticesCard }
                        blueCard
                    }
                    settingsCard
                    alarmCard
                    Text("폰과 맥 사이에서만 암호화해서 주고받고, 다른 서버는 거치지 않아요. 받은 알림은 맥에 저장하지 않아서 ATFM을 끄면 사라져요. 맥에는 페어링한 폰의 이름과 인증서만 남아요.")
                        .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                }
                .padding(.bottom, 6)
            }
            .scrollIndicators(.never)
        }
        .padding(.horizontal, 20)
        .confirmationDialog("\(unpairing?.name ?? "폰")과의 페어링을 지울까요?", isPresented: Binding(get: { unpairing != nil }, set: { if !$0 { unpairing = nil } })) {
            Button("페어링 지우기", role: .destructive) {
                if let device = unpairing { center.unpair(device.id) }
                unpairing = nil
            }
        } message: {
            Text("이 폰의 알림과 전화가 더는 오지 않아요. 다시 쓰려면 처음처럼 연결하면 돼요.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("폰 연결").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            if center.isConnected {
                Text("연결됨").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accent.opacity(0.14)))
            }
            Spacer()
            Menu {
                Button { center.refresh() } label: { Label("폰 다시 찾기 · 알림 새로 받기", systemImage: "arrow.clockwise") }
                    .disabled(!center.isOn)
                if center.isLooking {
                    Button { center.stopLooking() } label: { Label("새 폰 찾기 그만", systemImage: "xmark.circle") }
                } else {
                    Button { center.look() } label: { Label("새 폰 찾기", systemImage: "plus.circle") }.disabled(!center.isOn)
                }
                if !center.paired.isEmpty {
                    Divider()
                    ForEach(center.paired) { device in
                        Button(role: .destructive) { unpairing = device } label: { Label("\(device.name) 페어링 지우기…", systemImage: "trash") }
                    }
                }
            } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, 2)
    }

    // MARK: The phone

    private var mainCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: center.isConnected ? "smartphone" : "iphone.slash").font(.system(size: 20, weight: .medium))
                    .foregroundStyle(center.isConnected ? Theme.accent : Color.secondary).frame(width: 28)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text(center.phone?.name ?? "폰의 알림과 전화 받기").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(center.status).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { center.isOn }, set: { center.setOn($0) })).toggleStyle(.switch).labelsHidden()
            }
            if let phone = center.phone, phone.isLinked {
                HStack(spacing: 6) {
                    if let battery = phone.battery {
                        fact("\(battery.charge)%", battery.isCharging ? "battery.100percent.bolt" : Self.batterySymbol(battery.charge), tint: battery.isLow && !battery.isCharging ? .orange : nil)
                    }
                    if let signal = phone.signal { fact(signal.kind.isEmpty ? "신호 \(signal.bars)/4" : "\(signal.kind) · \(signal.bars)/4", "antenna.radiowaves.left.and.right") }
                    Spacer(minLength: 0)
                    Button { center.ring(phone.id) } label: { Label("폰 울리기", systemImage: "bell.and.waves.left.and.right") }
                        .controlSize(.small).help("폰이 큰 소리로 울려요. 폰에서 멈출 수 있어요.")
                    Button { center.ping(phone.id) } label: { Label("핑", systemImage: "dot.radiowaves.left.and.right") }
                        .controlSize(.small).help("폰에 알림 하나를 보내 연결을 확인해요")
                }
            }
            if !center.isOn {
                Text("안드로이드 폰에 KDE Connect 앱을 깔면, 폰에 오는 알림 · 메시지 · 전화가 이 맥에도 떠요. 켜 둔 동안만 같은 Wi-Fi에서 폰을 찾아요.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .card()
    }

    private func fact(_ text: String, _ symbol: String, tint: Color? = nil) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(tint ?? Color.secondary)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(Theme.chipFill(scheme)))
    }

    static func batterySymbol(_ charge: Int) -> String {
        switch charge {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private var networkCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").font(.system(size: 18)).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("폰을 찾는 신호가 나가지 않아요").font(.system(size: 12, weight: .semibold))
                Text("macOS가 로컬 네트워크 접근을 물으면 허용해 주세요. 이미 답했다면 시스템 설정 → 개인정보 보호 및 보안 → 로컬 네트워크에서 ATFM이 켜져 있는지 봐 주세요.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("설정 열기") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") { NSWorkspace.shared.open(url) }
            }
            .controlSize(.small)
        }
        .padding(12)
        .card()
    }

    private func troubleCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 14)).foregroundStyle(.orange)
            Text(text).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .card()
    }

    // MARK: First time

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("처음 연결하기").font(.system(size: 13, weight: .semibold))
            step(1, "폰에 KDE Connect 앱을 깔아요", "Play 스토어나 F-Droid에 있는 무료 공개 소스 앱이에요.")
            step(2, "폰과 맥을 같은 Wi-Fi에 연결해요", "학교 · 카페처럼 기기끼리 막아 둔 Wi-Fi라면 아래의 \u{201C}블루투스로도 연결\u{201D}을 켜세요.")
            step(3, "폰 앱에서 이 맥을 골라 페어링을 요청해요", "기기 목록에 \u{201C}\(PhoneCenter.macName())\u{201D}이 보여요. 요청하면 맥에 카드가 뜨고, 양쪽 코드가 같으면 수락하세요. 아래에 폰이 보이면 여기서 요청해도 돼요.")
            step(4, "폰 앱이 묻는 권한을 허용해요", "알림 접근을 허용해야 알림이 오고, 전화 · 연락처 권한이 있어야 누가 거는지 보여요.")
            foundList
            more
            Text("처음 켜면 macOS가 로컬 네트워크 접근을, 방화벽이 켜져 있으면 들어오는 연결도 물어봐요. 둘 다 허용해야 폰과 이어져요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .card()
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text("\(number)").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(Theme.accent)
                .frame(width: 20, height: 20).background(Circle().fill(Theme.accent.opacity(0.14)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    /// A paired phone is there already, and another one is being looked for.
    private var foundCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("새 폰 찾는 중").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("그만") { center.stopLooking() }.controlSize(.small)
            }
            foundList
            more
        }
        .padding(14)
        .card()
    }

    @ViewBuilder private var foundList: some View {
        if center.found.isEmpty {
            HStack(spacing: 8) {
                if center.isLooking { ProgressView().controlSize(.small) }
                Text(center.isLooking ? "폰에서 KDE Connect 앱을 열어 두세요" : "찾기를 멈췄어요").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !center.isLooking { Button("다시 찾기") { center.look() }.controlSize(.small) }
            }
            .padding(.top, 2)
        } else {
            VStack(spacing: 6) {
                ForEach(center.found) { device in
                    HStack(spacing: 10) {
                        Image(systemName: device.type == "tablet" ? "ipad" : device.type == "phone" ? "smartphone" : "desktopcomputer")
                            .font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            switch device.pairing {
                            case .none: Text("연결할 수 있어요").font(.system(size: 10.5)).foregroundStyle(.secondary)
                            case .asked(let code): Text("폰에 뜬 알림에서 수락을 눌러 주세요 · 코드 \(code)").font(.system(size: 10.5)).foregroundStyle(Theme.accent)
                            case .asking(let code): Text("폰이 요청했어요 · 코드 \(code)").font(.system(size: 10.5)).foregroundStyle(Theme.accent)
                            }
                        }
                        Spacer(minLength: 6)
                        switch device.pairing {
                        case .none: Button("연결") { center.pair(device.id) }.controlSize(.small)
                        case .asked: Button("취소") { center.reject(device.id) }.controlSize(.small)
                        case .asking:
                            Button("거절") { center.reject(device.id) }.controlSize(.small)
                            Button("수락") { center.accept(device.id) }.controlSize(.small).keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.chipFill(scheme)))
                }
            }
        }
    }

    /// For networks where the two do not find each other by themselves.
    private var more: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy(duration: 0.2)) { showsMore.toggle() } } label: {
                Label("폰이 안 보이면", systemImage: showsMore ? "chevron.down" : "chevron.right").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showsMore {
                let mine = center.addresses
                Text("학교 · 카페 Wi-Fi처럼 기기끼리 통신을 막는 곳에서는 서로 못 찾아요. 아래의 \u{201C}블루투스로도 연결\u{201D}을 켜 보세요."
                     + (mine.isEmpty ? "" : " 폰 앱의 \u{201C}IP로 기기 추가\u{201D}에 이 맥의 주소 \(mine.joined(separator: ", "))를 넣어도 돼요."))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack(spacing: 6) {
                    TextField("폰의 IP 주소 (예: 192.168.0.24)", text: $address)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12)).controlSize(.small)
                        .onSubmit(reach)
                    Button("찾기", action: reach).controlSize(.small).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let addressNote { Text(addressNote).font(.system(size: 10.5)).foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: Bluetooth, for Wi-Fi that keeps devices apart

    private var blueCard: some View {
        let linked = center.paired.contains { $0.isLinked && $0.overBluetooth }
        let known = center.paired.contains { $0.bluetooth != nil }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 17, weight: .medium))
                    .foregroundStyle(linked ? Theme.accent : Color.secondary).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("블루투스로도 연결").font(.system(size: 13, weight: .semibold))
                    Text(blueLine(linked: linked, known: known)).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { center.usesBluetooth }, set: { center.setBluetooth($0) })).toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            if center.usesBluetooth {
                if center.blueState == .denied {
                    Button("블루투스 권한 설정 열기") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") { NSWorkspace.shared.open(url) }
                    }
                    .controlSize(.small)
                }
                if !known, center.blueState != .denied {
                    step(1, "맥과 폰을 블루투스로 페어링해요", "시스템 설정 → 블루투스에서 폰을 연결하거나, 폰의 블루투스 설정에서 이 맥을 고르세요. 양쪽에 같은 숫자가 뜨면 확인해요. Wi-Fi 페어링과는 따로 한 번 해야 해요.")
                    step(2, "폰의 KDE Connect 앱에서 블루투스를 켜요", "앱 왼쪽 메뉴 → Settings에서 \u{201C}Enable bluetooth (beta)\u{201D}를 켜고, 근처 기기 권한을 허용하세요.")
                    step(3, "폰 화면을 켠 채로 아래 버튼을 눌러요", center.paired.isEmpty ? "폰이 위쪽 목록에 나타나면 \u{201C}연결\u{201D}을 누르고, 폰에 뜬 알림에서 수락하세요." : "이미 페어링한 폰이라면 몇 초 안에 저절로 이어져요.")
                    HStack(spacing: 6) {
                        Button("블루투스 설정 열기") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") { NSWorkspace.shared.open(url) }
                        }
                        .controlSize(.small)
                        Button("폰 찾기") { if center.paired.isEmpty { center.look() } else { center.refresh() } }.controlSize(.small)
                        Spacer(minLength: 0)
                    }
                }
                Text("블루투스가 닿는 거리(10 m쯤)에서만 되고 Wi-Fi보다 느려요. 서로 보이는 Wi-Fi에서는 Wi-Fi를 먼저 써요. 블루투스로는 맥과 블루투스로 페어링한 기기와만 주고받고, 주변을 검색하지 않아요. 폰 앱에서는 아직 시험(beta) 기능이에요.")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .card()
    }

    private func blueLine(linked: Bool, known: Bool) -> String {
        guard center.usesBluetooth else { return "학교 · 카페처럼 기기끼리 막아 둔 Wi-Fi에서도 폰과 이어져요" }
        switch center.blueState {
        case .asking: return "macOS가 블루투스 사용을 물으면 허용해 주세요"
        case .denied: return "블루투스 권한이 꺼져 있어요. 시스템 설정 → 개인정보 보호 및 보안 → 블루투스에서 ATFM을 켜 주세요."
        case .noPower: return "맥의 블루투스가 꺼져 있어요. 켜면 바로 폰을 찾아요."
        case .off, .on:
            if linked { return "지금 블루투스로 이어져 있어요" }
            if center.isConnected { return "지금은 Wi-Fi로 이어져 있어요. Wi-Fi가 막히면 블루투스로 넘어가요." }
            return known ? "폰이 가까이 오면 저절로 이어져요. 바로 찾으려면 폰 화면을 켜 보세요." : "아래 세 가지를 한 번만 하면 돼요"
        }
    }

    private func reach() {
        addressNote = center.reach(address) ? "그 주소로 신호를 보냈어요. 폰 앱이 켜져 있으면 곧 나타나요." : "같은 네트워크의 주소가 아니에요 (192.168.x.x 같은 주소여야 해요)"
    }

    // MARK: A call

    private func callCard(_ call: PhoneCall) -> some View {
        HStack(spacing: 12) {
            PhoneCallFace(call: call, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(PhoneToastCard.title(call.state)).font(.system(size: 11, weight: .medium)).foregroundStyle(call.state == .missed ? Color.orange : Color.secondary)
                Text(call.who).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if let detail = call.detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            if call.state == .ringing {
                if center.ringerMuted {
                    Label("벨소리를 껐어요", systemImage: "bell.slash.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    Button { center.muteRinger() } label: { Label("벨소리 끄기", systemImage: "bell.slash") }.controlSize(.small)
                }
            }
        }
        .padding(14)
        .card()
    }

    // MARK: Notifications

    private var noticesCard: some View {
        let notices = center.book.notices
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(notices.isEmpty ? "폰의 알림" : "폰의 알림 \(notices.count)개").font(.system(size: 13, weight: .semibold))
                Spacer()
                if notices.contains(where: { $0.isClearable || $0.isLocal }) {
                    Button("모두 지우기") { center.dismissAll() }.controlSize(.small).help("폰에서도 지워요")
                }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
            if notices.isEmpty {
                Text(center.isConnected ? "지금 폰에 쌓인 알림이 없어요" : "폰이 연결되면 여기에 보여요")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.bottom, 12)
            } else {
                TimelineView(.everyMinute) { moment in
                    VStack(spacing: 0) {
                        ForEach(notices) { notice in
                            PhoneNoticeRow(center: center, notice: notice, now: moment.date)
                            if notice.id != notices.last?.id { Divider().opacity(0.4).padding(.leading, 52) }
                        }
                    }
                }
                .padding(.bottom, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: Settings

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("카드").font(.system(size: 13, weight: .semibold))
            Toggle("알림이 오면 화면 구석에 카드 띄우기", isOn: $center.pops).font(.system(size: 12)).toggleStyle(.checkbox)
            Toggle("전화가 오면 카드 띄우기", isOn: $center.callPops).font(.system(size: 12)).toggleStyle(.checkbox)
            Toggle("카드에는 앱 이름만 (내용 숨기기)", isOn: $center.hidesText).font(.system(size: 12)).toggleStyle(.checkbox)
            Toggle("전화가 오면 맥에서 재생 중인 소리 멈추기", isOn: $center.pausesMusic).font(.system(size: 12)).toggleStyle(.checkbox)
            HStack {
                Text("카드 위치").font(.system(size: 12))
                Spacer()
                Picker("", selection: $center.corner) { ForEach(PhoneCorner.allCases) { Text($0.title).tag($0) } }
                    .labelsHidden().fixedSize().controlSize(.small)
            }
            if !center.quietApps.isEmpty {
                Divider().opacity(0.5)
                Text("카드로 띄우지 않는 앱").font(.system(size: 11)).foregroundStyle(.secondary)
                PhoneQuietChips(items: center.quietApps) { app in center.setQuiet(app, false) }
            }
            Text("채팅 프라이버시가 켜져 있는 동안에는 카드에 내용을 숨겨요. 화면이 잠겨 있으면 카드를 띄우지 않아요. 맥에도 같은 앱이 있어서 알림이 두 번 뜨면, 알림을 우클릭해서 그 앱은 카드로 띄우지 않게 하세요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .card()
    }

    // MARK: Alarms

    private var alarmCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("폰 알람을 맥에서도 알기", systemImage: "alarm").font(.system(size: 13, weight: .semibold))
            Text("울리는 중인 알람은 폰이 알림으로 넘겨주지 않아요 (\u{201C}곧 울릴 알람\u{201D} · \u{201C}놓친 알람\u{201D} 같은 알림은 와요). 울릴 때 맥에 카드를 띄우려면, 폰의 자동화 앱(Tasker, MacroDroid 등)에서 \u{201C}알람이 울릴 때 → 아래 주소 열기\u{201D}를 만들어 두세요.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let address = center.alarmAddress {
                HStack(spacing: 6) {
                    Text(address).font(.system(size: 10.5, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.chipFill(scheme)))
                    Button(copied ? "복사됨" : "복사") {
                        center.copy?(address)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
                    }
                    .controlSize(.small)
                }
                Text("KDE Connect 앱의 \u{201C}명령 실행\u{201D}에도 \u{201C}알람이 울려요\u{201D}가 생겨요. 눌러 보면 맥에 카드가 떠요.")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("폰 연결을 한 번 켜면 주소가 만들어져요.").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .card()
    }
}

/// One notification in the list.
private struct PhoneNoticeRow: View {
    let center: PhoneCenter
    let notice: PhoneNotice
    let now: Date
    @State private var hovered = false
    @State private var answering = false
    @State private var answer = ""
    @FocusState private var typing: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            PhoneAppIcon(center: center, notice: notice, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(notice.app).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                    Text(Self.ago(notice.time, now)).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    if center.quietApps.contains(notice.app) { Image(systemName: "bell.slash").font(.system(size: 9)).foregroundStyle(.tertiary).help("이 앱은 카드로 띄우지 않아요") }
                    Spacer(minLength: 0)
                }
                if !notice.title.isEmpty { Text(notice.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1) }
                if !notice.text.isEmpty {
                    Text(notice.text).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.8)).lineLimit(hovered || answering ? 8 : 2)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if answering {
                    HStack(spacing: 6) {
                        TextField("답장", text: $answer, axis: .vertical)
                            .textFieldStyle(.plain).font(.system(size: 12)).lineLimit(1...4)
                            .focused($typing)
                            .onSubmit(send)
                            .onExitCommand { answering = false }
                        Button(action: send) {
                            Image(systemName: "arrow.up.circle.fill").font(.system(size: 17))
                                .foregroundStyle(isEmpty ? Color.secondary.opacity(0.5) : Theme.accent)
                        }
                        .buttonStyle(.plain).disabled(isEmpty)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.chipFill(scheme)))
                    .padding(.top, 3)
                } else if hovered {
                    HStack(spacing: 5) {
                        if notice.canReply { chip("답장", "arrowshape.turn.up.left") { startAnswer() } }
                        ForEach(notice.actions.prefix(3), id: \.self) { action in chip(action, nil) { center.act(notice.id, action) } }
                        if notice.isClearable || notice.isLocal { chip("지우기", "trash") { center.dismiss(notice.id) } }
                    }
                    .padding(.top, 3)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(hovered ? Theme.hoverFill(scheme) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .contextMenu {
            if notice.canReply { Button("답장") { startAnswer() } }
            ForEach(notice.actions, id: \.self) { action in Button(action) { center.act(notice.id, action) } }
            if notice.isClearable || notice.isLocal { Button("폰에서도 지우기") { center.dismiss(notice.id) } }
            Divider()
            if center.quietApps.contains(notice.app) {
                Button("\(notice.app) 알림을 다시 카드로 띄우기") { center.setQuiet(notice.app, false) }
            } else {
                Button("\(notice.app) 알림은 카드로 띄우지 않기") { center.setQuiet(notice.app, true) }
            }
        }
    }

    private var isEmpty: Bool { answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func startAnswer() {
        answering = true
        DispatchQueue.main.async { typing = true }
    }

    private func send() {
        guard !isEmpty else { return }
        center.reply(notice.id, answer)
        answer = ""
        answering = false
    }

    private func chip(_ title: String, _ symbol: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let symbol { Label(title, systemImage: symbol).labelStyle(.titleAndIcon) } else { Text(title) }
            }
            .font(.system(size: 10.5, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(Theme.chipFill(scheme)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    static func ago(_ time: Date, _ now: Date) -> String {
        let seconds = now.timeIntervalSince(time)
        if seconds < 60 { return "방금" }
        if seconds < 3_600 { return "\(Int(seconds / 60))분 전" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600))시간 전" }
        let format = DateFormatter()
        format.locale = Locale(identifier: "ko_KR")
        format.dateFormat = "M월 d일"
        return format.string(from: time)
    }
}

/// Names with an × each, wrapping onto as many lines as they need.
private struct PhoneQuietChips: View {
    let items: [String]
    let remove: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        PhoneChipRows(spacing: 5) {
            ForEach(items, id: \.self) { item in
                HStack(spacing: 4) {
                    Text(item).font(.system(size: 11)).lineLimit(1)
                    Button { remove(item) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary) }
                        .buttonStyle(.plain).help("다시 카드로 띄우기")
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule().fill(Theme.chipFill(scheme)))
            }
        }
    }
}

private struct PhoneChipRows: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        let rows = place(subviews, width)
        return CGSize(width: width, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for item in place(subviews, bounds.width) {
            subviews[item.index].place(at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + item.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, _ width: CGFloat) -> [(index: Int, x: CGFloat, y: CGFloat, height: CGFloat)] {
        var out: [(index: Int, x: CGFloat, y: CGFloat, height: CGFloat)] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            out.append((index, x, y, size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return out
    }
}
