import Combine
import SwiftUI

struct BroadcastStatusResponse: Decodable {
    let live: Bool
    let width: Int
    let height: Int
    let fps: Int
    let actualFps: Double
    let bitrateMbps: Double
    let h264Viewers: Int
    let mjpegViewers: Int
    let orientation: Int
    let audioViewers: Int
    let maxDimension: Int
}

enum QualityPreset: String, CaseIterable, Identifiable {
    case smooth720 = "720p 省流"
    case hd1080 = "1080p 高清"
    case ultra60 = "1080p 60fps"

    var id: String { rawValue }

    var maxDimension: Int {
        switch self {
        case .smooth720: return 1280
        case .hd1080: return 1920
        case .ultra60: return 1920
        }
    }

    var fps: Int {
        switch self {
        case .smooth720: return 30
        case .hd1080: return 30
        case .ultra60: return 60
        }
    }

    var bitrateMbps: Double {
        switch self {
        case .smooth720: return 5.0
        case .hd1080: return 8.0
        case .ultra60: return 12.0
        }
    }
}

final class NearCastViewModel: ObservableObject {
    @Published var endpoints: [LocalNetworkEndpoint] = []
    @Published var selectedEndpointID: String?
    @Published var status: BroadcastStatusResponse?
    @Published var isScreenCaptured: Bool = false
    @Published var copiedToast: Bool = false
    @Published var selectedPreset: QualityPreset = .ultra60

    private var timer: Timer?
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.0
        config.timeoutIntervalForResource = 1.5
        self.session = URLSession(configuration: config)

        refreshNetwork()
        startPolling()
    }

    deinit {
        timer?.invalidate()
    }

    var primaryEndpoint: LocalNetworkEndpoint? {
        if let selectedID = selectedEndpointID,
           let match = endpoints.first(where: { $0.id == selectedID }) {
            return match
        }
        return endpoints.first
    }

    var primaryURLString: String {
        primaryEndpoint?.urlString(port: 8080) ?? "http://请连接 Wi-Fi 或开启个人热点:8080"
    }

    var isBroadcastLive: Bool {
        status?.live == true
    }

    var totalViewers: Int {
        (status?.h264Viewers ?? 0) + (status?.mjpegViewers ?? 0)
    }

    func refreshNetwork() {
        let list = NetworkAddressHelper.localEndpoints()
        DispatchQueue.main.async {
            self.endpoints = list
            if self.selectedEndpointID == nil || !list.contains(where: { $0.id == self.selectedEndpointID }) {
                self.selectedEndpointID = list.first?.id
            }
        }
    }

    func copyPrimaryURL() {
        guard let url = primaryEndpoint?.urlString(port: 8080) else { return }
        UIPasteboard.general.string = url
        withAnimation {
            copiedToast = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation {
                self.copiedToast = false
            }
        }
    }

    func applyPreset(_ preset: QualityPreset) {
        selectedPreset = preset
        guard let url = URL(string: "http://127.0.0.1:8080/api/config") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "maxDimension": preset.maxDimension,
            "fps": preset.fps,
            "bitrateMbps": preset.bitrateMbps
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        session.dataTask(with: request) { _, _, _ in }.resume()
    }

    private func startPolling() {
        pollOnce()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.pollOnce()
        }
    }

    private func pollOnce() {
        let captured = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.isCaptured ?? false

        DispatchQueue.main.async {
            self.isScreenCaptured = captured
        }

        guard let url = URL(string: "http://127.0.0.1:8080/api/status") else { return }
        session.dataTask(with: url) { [weak self] data, response, _ in
            guard let self = self else { return }
            if let http = response as? HTTPURLResponse,
               http.statusCode == 200,
               let data = data,
               let decoded = try? JSONDecoder().decode(BroadcastStatusResponse.self, from: data) {
                DispatchQueue.main.async {
                    self.status = decoded
                }
            } else {
                DispatchQueue.main.async {
                    self.status = nil
                }
            }
        }.resume()
    }
}

struct ContentView: View {
    @StateObject private var vm = NearCastViewModel()
    @State private var pickerTriggerToken: Int = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    statusHeaderCard
                    broadcastActionButton
                    connectionCard
                    if vm.isBroadcastLive {
                        liveQualityCard
                    }
                    quickGuideCard
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("NearCast")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        vm.refreshNetwork()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("刷新网络地址")
                }
            }
            .overlay(alignment: .bottom) {
                if vm.copiedToast {
                    Text("已复制投屏地址")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.82), in: Capsule())
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }

    private var statusHeaderCard: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(vm.isBroadcastLive ? Color.green : Color.orange)
                .frame(width: 12, height: 12)
                .shadow(color: (vm.isBroadcastLive ? Color.green : Color.orange).opacity(0.6), radius: 5)

            VStack(alignment: .leading, spacing: 3) {
                Text(vm.isBroadcastLive ? "投屏服务运行中" : "等待开始投屏")
                    .font(.headline)
                if let s = vm.status, s.live {
                    Text("\(s.width)×\(s.height) · \(Int(s.actualFps.rounded())) fps · \(vm.totalViewers) 台设备观看")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("iPad 无需侧载，用 Safari 打开下方地址即可全屏观看")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var broadcastActionButton: some View {
        ZStack {
            BroadcastPickerRepresentable(triggerToken: pickerTriggerToken)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)

            Button {
                pickerTriggerToken += 1
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: vm.isBroadcastLive ? "stop.circle.fill" : "play.tv.fill")
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vm.isBroadcastLive ? "正在投屏（点击管理 / 停止）" : "开始屏幕投屏")
                            .font(.headline)
                        Text(vm.isBroadcastLive ? "可在控制中心或此处随时结束" : "在弹出菜单中点击「开始直播」即可")
                            .font(.caption)
                            .opacity(0.88)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .opacity(0.8)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .background(
                    LinearGradient(
                        colors: vm.isBroadcastLive
                            ? [Color.red.opacity(0.92), Color.pink.opacity(0.85)]
                            : [Color.blue, Color.indigo],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var connectionCard: some View {
        VStack(spacing: 14) {
            HStack {
                Label("iPad 访问地址", systemImage: "ipad.landscape")
                    .font(.headline)
                Spacer()
                if let ep = vm.primaryEndpoint {
                    Text(ep.label)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                        .foregroundStyle(.blue)
                }
            }

            if let ep = vm.primaryEndpoint,
               let qr = NetworkAddressHelper.generateQRCode(from: ep.urlString(port: 8080)) {
                Image(uiImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 176, height: 176)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.06), radius: 6, y: 2)

                Button {
                    vm.copyPrimaryURL()
                } label: {
                    HStack {
                        Text(ep.urlString(port: 8080))
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer()
                        Image(systemName: "doc.on.doc")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                if vm.endpoints.count > 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("检测到多个本地网络（点击切换）：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(vm.endpoints) { item in
                            Button {
                                vm.selectedEndpointID = item.id
                            } label: {
                                HStack {
                                    Text(item.label)
                                        .font(.caption.weight(.medium))
                                    Spacer()
                                    Text(item.urlString(port: 8080))
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    vm.primaryEndpoint?.id == item.id
                                        ? Color.blue.opacity(0.12)
                                        : Color(.tertiarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("未检测到局域网或热点 IP")
                        .font(.subheadline.weight(.medium))
                    Text("请让 iPhone 和 iPad 连接同一个 Wi-Fi，或在户外开启 iPhone 个人热点给 iPad 连接，然后点右上角刷新。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 16)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var liveQualityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("实时画质挡位", systemImage: "slider.horizontal.3")
                .font(.headline)

            Picker("画质挡位", selection: Binding(
                get: { vm.selectedPreset },
                set: { vm.applyPreset($0) }
            )) {
                ForEach(QualityPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .pickerStyle(.segmented)

            Text("也可以直接在 iPad 网页控制栏切换「高清 H.264 / 极速 MJPEG」和声音开关。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var quickGuideCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("3 步无感互联（iPad 免侧载）", systemImage: "sparkles")
                .font(.headline)

            guideRow(num: "1", text: "让 iPhone 和 iPad 连接同一个 Wi-Fi（没路由器时 iPhone 开热点给 iPad 连，不耗流量）。")
            guideRow(num: "2", text: "点击上方「开始屏幕投屏」，在系统弹窗中点「开始直播」。")
            guideRow(num: "3", text: "用 iPad 相机扫码或 Safari 打开上方地址，点 Safari 分享 →「添加到主屏幕」，以后桌面一点即全屏直连！")
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func guideRow(num: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(num)
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Color.blue, in: Circle())
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }
}
