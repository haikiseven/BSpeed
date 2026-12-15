import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.dashboard) private var palette
    @EnvironmentObject private var engine: SpeedTestEngine
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var history = ResultHistory()
    @State private var settings = false
    @State private var nodes = false
    @State private var temporary: IperfInput?
    private var active: SpeedTestConfiguration { temporary?.applying(to: engine.configuration) ?? engine.configuration }
    @State private var family: IPFamily = .ipv4
    @AppStorage("protectIP") private var protectIP = true
    @State private var capturing = UIScreen.main.isCaptured
    @State private var revealIP = false

    private var result: SpeedTestResult? {
        guard !engine.isRunning else { return nil }
        return engine.latestResults.first { $0.family == family } ?? engine.latestResults.first
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        header
                        RunningTestView(result: result, size: proxy.size)
                            .frame(minHeight: max(0, proxy.size.height - 220))
                        if let error = engine.lastError {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.subheadline).foregroundStyle(.red).padding(.top, 12)
                        }
                        nodeLine
                            .transition(.opacity.combined(with: .offset(y: 6)))
                        addressLine
                        networkLine
                        actionButton.padding(.top, 12)
                    }
                    .frame(maxWidth: 940).padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 18)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: result?.nodeHost ?? engine.liveNode?.host)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(palette.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $settings) {
                SettingsView(config: engine.configuration, temporary: temporary) { updated in
                    if updated != engine.configuration { save(updated) }
                }
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $nodes) {
                NodePickerView(config: engine.configuration, temporary: temporary, select: select) { input in
                    temporary = input
                    nodes = false
                    start(input)
                }
                .presentationDragIndicator(.visible)
            }
        }
        .environmentObject(history)
        .tint(palette.text)
        .alert("历史记录", isPresented: Binding(get: { history.error != nil }, set: { if !$0 { history.error = nil } })) {
            Button("好") { history.error = nil }
        } message: { Text(history.error ?? "") }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { revealIP = false }
            if phase == .background { engine.cancel() }
            UIApplication.shared.isIdleTimerDisabled = phase == .active && engine.isRunning
        }
        .onChange(of: engine.isRunning, initial: true) { _, running in
            UIApplication.shared.isIdleTimerDisabled = running && scenePhase == .active
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            capturing = UIScreen.main.isCaptured
            revealIP = false
        }
        .onChange(of: result?.family ?? engine.currentFamily) { revealIP = false }
        .onDisappear { revealIP = false }
        .task(id: revealIP) {
            guard revealIP else { return }
            do { try await Task.sleep(for: .seconds(8)); revealIP = false } catch { return }
        }
    }

    @ViewBuilder private var addressLine: some View {
        if let ip = engine.publicIPs[result?.family ?? engine.currentFamily], engine.isRunning || result != nil {
            Button {
                if protectIP { revealIP.toggle() } else { protectIP = true }
            } label: {
                address(ip).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(capturing || scenePhase != .active)
                .accessibilityHint(protectIP && !revealIP ? "轻点显示 8 秒" : "轻点隐藏 IP")
                .font(.footnote).foregroundStyle(palette.muted)
                .transaction { $0.animation = nil }
        }
    }

    private func address(_ ip: String) -> some View {
        LabeledContent("公网 IP") {
            if (protectIP && !revealIP) || capturing || scenePhase != .active {
                Label("已隐藏", systemImage: "eye.slash")
            } else {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(verbatim: ip).monospacedDigit()
                    if let location = NodeLocation.lookup(ip) {
                        Text(verbatim: location.label).font(.caption)
                    }
                }
                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true).privacySensitive()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("BSpeed").font(.system(size: 22, weight: .semibold))
            Button { nodes = true } label: {
                dropdown(active.service.rawValue)
                    .font(.subheadline.weight(.medium)).foregroundStyle(palette.muted)
            }.accessibilityLabel("选择节点").accessibilityValue(active.service.rawValue)
            Spacer()
            NavigationLink { HistoryView() } label: { tool("clock.arrow.circlepath", name: "历史记录") }
            Button { settings = true } label: { tool("slider.horizontal.3", name: "测速设置") }
        }
        .buttonStyle(.plain).disabled(engine.isRunning).foregroundStyle(palette.text)
    }

    private func tool(_ symbol: String, name: String) -> some View {
        Image(systemName: symbol).font(.system(size: 17))
            .frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel(name).help(name)
    }

    @ViewBuilder private var nodeLine: some View {
        let live = engine.isRunning ? engine.liveNode : nil
        let ip = result?.nodeHost ?? live?.host ?? ""
        if !ip.isEmpty {
            let label = result?.nodeLabel ?? live?.nodeLabel(for: active.service) ?? ""
            ViewThatFits(in: .horizontal) {
                HStack {
                    Label(label, systemImage: "server.rack").fixedSize()
                    Spacer(minLength: 8)
                    Text(ip).monospacedDigit().fixedSize().textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Label(label, systemImage: "server.rack")
                    Text(ip).monospacedDigit().textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.font(.subheadline).foregroundStyle(palette.text).padding(.top, 8)
        } else if let address = selectedAddress {
            Button { nodes = true } label: {
                Label(address, systemImage: "server.rack").lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading).font(.subheadline).padding(.top, 8)
            }.disabled(engine.isRunning)
        }
    }

    private var selectedAddress: String? {
        if active.service == .iperf { return active.iperfTarget?.address }
        if active.service == .cnSpeed { return active.cnSummary }
        guard active.service == .apple else { return nil }
        let addresses = active.families.compactMap { active.appleNodes?[$0.rawValue] }
        return addresses.isEmpty ? nil : addresses.joined(separator: " / ")
    }

    private var networkLine: some View {
        let stage = engine.state == .discovering ? engine.progress.message :
            (engine.state == .connecting && engine.progress.phase != .latency ? MeasurementPhase.connecting.title : engine.progress.phase.title)
        return HStack(spacing: 8) {
            NetworkLabel(monitor: engine.networkMonitor, recorded: result?.network)
            if let result, engine.latestResults.count > 1 {
                Menu {
                    Picker("地址族", selection: $family) {
                        ForEach(engine.latestResults) { Text($0.family.rawValue).tag($0.family) }
                    }
                } label: { dropdown(result.family.rawValue) }
            } else {
                Text(result?.family.rawValue ?? (engine.isRunning ? engine.currentFamily.rawValue :
                    active.families.map(\.rawValue).joined(separator: " + ")))
            }
            Spacer(minLength: 4)
            if let result {
                NavigationLink { ResultView(result: result) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: result.interrupted == true ? "stop.circle" : "checkmark.circle.fill").foregroundStyle(palette.down)
                            .accessibilityHidden(true)
                        Text(result.interrupted == true ? "部分结果" : "详情")
                        Image(systemName: "chevron.right").font(.caption.weight(.medium))
                    }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .trailing)))
            } else if engine.isRunning {
                HStack(spacing: 7) {
                    if engine.state == .connecting || engine.state == .discovering || engine.progress.phase == .latency {
                        ProgressView().controlSize(.small)
                    }
                    Text(stage).id(stage).transition(.push(from: .bottom))
                    if let ms = engine.liveSamples[engine.progress.phase]?.last?.elapsedMilliseconds {
                        Text(Duration.seconds(ms / 1000).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
                    }
                }
            } else {
                Button { nodes = true } label: {
                    dropdown("选择节点").foregroundStyle(palette.text)
                }.buttonStyle(.plain)
            }
        }
        .frame(minHeight: 44).lineLimit(1).minimumScaleFactor(0.75)
        .font(.subheadline).foregroundStyle(palette.muted).tint(palette.muted)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: stage)
        .animation(reduceMotion ? nil : .snappy(duration: 0.32), value: engine.state)
    }

    private func dropdown(_ title: String) -> some View {
        HStack(spacing: 5) { Text(title); Image(systemName: "chevron.down").font(.caption2.bold()) }
            .frame(minHeight: 44).contentShape(Rectangle())
    }

    private func select(_ config: SpeedTestConfiguration) {
        nodes = false
        guard temporary != nil || config != engine.configuration else { return }
        temporary = nil
        save(config)
    }

    private func save(_ config: SpeedTestConfiguration) {
        engine.clearDisplay()
        engine.configuration = config
        UserDefaults.standard.set(try? JSONEncoder().encode(config), forKey: "BSpeed.settings")
    }

    private func start(_ input: IperfInput?) {
        revealIP = false
        family = (input?.applying(to: engine.configuration) ?? engine.configuration).families[0]
        engine.start(history: history, temporary: input)
    }

    private var actionButton: some View {
        let running = engine.isRunning
        let title = engine.state == .stopping ? "正在停止…" : running ? "停止测速" :
            result == nil ? "开始测速" : "重新测速"
        return Button {
            if running { engine.cancel() }
            else { start(temporary) }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: running ? "stop.fill" : result == nil ? "play.fill" : "arrow.clockwise")
                    .contentTransition(.symbolEffect(.replace)).font(.subheadline.bold()).accessibilityHidden(true)
                Text(title).contentTransition(.opacity)
            }
                .font(.headline).frame(maxWidth: 450, minHeight: 56)
                .foregroundStyle(palette.canvas)
                .background {
                    palette.text
                    if running {
                        GeometryReader { proxy in
                            Rectangle().fill(palette.canvas.opacity(0.18))
                                .frame(width: proxy.size.width * engine.progress.progress)
                                .animation(reduceMotion ? nil : .linear(duration: 0.46), value: engine.progress.progress)
                        }
                        .transition(.opacity)
                    }
                }
                .clipShape(Capsule())
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: title)
        }.buttonStyle(TestButtonStyle()).disabled(engine.state == .stopping)
    }
}

private struct TestButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: configuration.isPressed)
    }
}

private struct NetworkLabel: View {
    @ObservedObject var monitor: NetworkMonitor
    let recorded: NetworkKind?

    var body: some View {
        let kind = recorded ?? monitor.networkKind
        HStack(spacing: 6) {
            Image(systemName: kind == .wifi ? "wifi" : kind == .cellular ? "cellularbars" : "network")
            Text(kind.rawValue)
        }
    }
}

private struct SettingsView: View {
    @Environment(\.dashboard) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("appearance") private var appearance = Appearance.system
    @AppStorage("protectIP") private var protectIP = true
    @Environment(\.dismiss) private var dismiss
    @State var config: SpeedTestConfiguration
    @State private var customDuration = false
    @State private var seconds = ""
    private let presets = [5, 15, 30, 60, 300, 1800, 3600]
    let save: (SpeedTestConfiguration) -> Void

    let temporary: IperfInput?
    private var active: SpeedTestConfiguration { temporary?.applying(to: config) ?? config }

    init(config: SpeedTestConfiguration, temporary: IperfInput?, save: @escaping (SpeedTestConfiguration) -> Void) {
        self.temporary = temporary
        _config = State(initialValue: config)
        _seconds = State(initialValue: String(config.durationSeconds))
        _customDuration = State(initialValue: !presets.contains(config.durationSeconds))
        self.save = save
    }

    private var duration: Int { customDuration ? Int(seconds) ?? 0 : config.durationSeconds }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let fixed = active.fixedFamily {
                        LabeledContent("IP 版本", value: fixed.rawValue)
                    } else if temporary?.singleDirection != nil, config.selectedMode == .both {
                        LabeledContent("IP 版本", value: active.families[0].rawValue)
                    } else {
                        Picker("IP 版本", selection: Binding(get: { config.selectedMode }, set: { config.addressMode = $0 })) {
                            ForEach(AddressMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    }
                    Picker("延迟测量", selection: Binding(get: { active.latencyMethod }, set: { method in
                        let service = active.service
                        config.setLatency(method, for: service)
                    })) {
                        ForEach(active.service.latencyMethods, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if let direction = temporary?.singleDirection {
                        LabeledContent("测试方向", value: direction.rawValue)
                    } else {
                        Picker("测试方向", selection: Binding(get: { config.direction ?? .both }, set: { config.direction = $0 })) {
                            ForEach(TestDirection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    }
                    Picker("每阶段时长", selection: Binding(get: { customDuration ? 0 : config.durationSeconds }, set: { value in
                        customDuration = value == 0
                        if value != 0 { config.durationSeconds = value; seconds = String(value) }
                    })) {
                        ForEach(presets, id: \.self) { value in
                            Text(value < 60 ? "\(value) 秒" : "\(value / 60) 分钟").tag(value)
                        }
                        Text("自定义").tag(0)
                    }
                    if customDuration {
                        LabeledContent("秒数") {
                            TextField("1 至 86400", text: $seconds).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                    }
                    if temporary?.singleDirection == nil {
                        Picker("连接方式", selection: $config.mode) {
                            Text("仅多线程").tag(TestMode.quick)
                            Text("单线程 + 多线程").tag(TestMode.comparison)
                        }
                    }
                    if active.direction != .upload { threads($config.downloadThreads, download: true) }
                    if active.direction != .download { threads($config.uploadThreads, download: false) }
                } footer: {
                    if SpeedTestConfiguration.durationRange.contains(duration) {
                        let total = (duration + config.warmupSeconds) * active.phases.count * active.families.count
                        Text("含预热共 \(Duration.seconds(total).formatted(.time(pattern: .hourMinuteSecond)))").monospacedDigit()
                    } else { Text("请输入 1 至 86400 秒").foregroundStyle(.red) }
                }.tint(palette.muted).listRowBackground(palette.panel)
                Section {
                    Toggle("自动保存记录", isOn: Binding(get: { config.autoSave ?? true }, set: { config.autoSave = $0 }))
                    Toggle("隐藏公网 IP", isOn: $protectIP)
                    GeoIPMenu()
                    Picker("外观", selection: $appearance) {
                        Text("跟随系统").tag(Appearance.system)
                        Text("浅色").tag(Appearance.light)
                        Text("深色").tag(Appearance.dark)
                    }.tint(palette.muted)
                }.listRowBackground(palette.panel)
                Section {
                    NavigationLink("测速说明") { MeasurementGuideView() }
                    NavigationLink { AboutView() } label: {
                        LabeledContent("关于 BSpeed", value: AboutView.version)
                    }
                }.listRowBackground(palette.panel)
            }
            .pickerStyle(.menu)
            .listSectionSpacing(20)
            .scrollDismissesKeyboard(.interactively)
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: config.direction)
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: customDuration)
            .scrollContentBackground(.hidden).background(palette.canvas)
            .navigationTitle("测速设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }.tint(palette.text)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", systemImage: "checkmark") {
                        config.durationSeconds = duration
                        save(config)
                        dismiss()
                    }.disabled(!SpeedTestConfiguration.durationRange.contains(duration))
                }
            }
        }.tint(palette.down).preferredColorScheme(appearance.scheme)
    }

    private func threads(_ count: Binding<Int>, download: Bool) -> some View {
        Stepper(value: count, in: 1...16) {
            HStack(spacing: 8) {
                Text(download ? "下载并发" : "上传并发")
                Spacer()
                Text("\(count.wrappedValue) 路").monospacedDigit().foregroundStyle(palette.muted)
                    .contentTransition(.numericText(value: Double(count.wrappedValue)))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: count.wrappedValue)
            }
        }
    }
}

private struct GeoIPMenu: View {
    @State private var selecting = false
    @State private var removing = false
    @State private var busy = false
    @State private var errorText: String?
    @State private var imported = GeoIPStore.shared.hasImport
    @State private var hasQQWry = GeoIPStore.shared.current != nil

    var body: some View {
        Menu {
            Button(imported ? "替换 QQWry" : "导入 QQWry", systemImage: "square.and.arrow.down") {
                selecting = true
            }
            if imported {
                Button("移除导入的数据库", systemImage: "trash", role: .destructive) { removing = true }
            }
        } label: {
            HStack {
                Text("IP 归属地").foregroundStyle(.primary)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Text(hasQQWry ? "QQWry" : "ip2region").foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(busy)
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): update { try await GeoIPStore.shared.install(from: url) }
            case .failure(let error): errorText = error.localizedDescription
            }
        }
        .confirmationDialog("移除导入的 QQWry 数据库？", isPresented: $removing, titleVisibility: .visible) {
            Button("移除", role: .destructive) { update { try await GeoIPStore.shared.remove() } }
        }
        .alert("数据库更新失败", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好") { errorText = nil }
        } message: { Text(errorText ?? "") }
    }

    private func update(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action()
                imported = GeoIPStore.shared.hasImport
                hasQQWry = GeoIPStore.shared.current != nil
            } catch { errorText = error.localizedDescription }
        }
    }
}
