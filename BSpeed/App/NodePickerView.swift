import SwiftUI

struct NodePickerView: View {
    @Environment(\.dashboard) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("BSpeed.iperfFavorites") private var favoritesData: Data?
    @State private var text = ""
    @State private var region = ""
    @State private var saving = false
    @State private var direction: TestDirection?
    @State private var family = IPFamily.ipv4
    @FocusState private var editing: Bool
    let config: SpeedTestConfiguration
    let temporary: IperfInput?
    let select: (SpeedTestConfiguration) -> Void
    let run: (IperfInput) -> Void

    private var favorites: [IperfTarget] {
        if let favoritesData, let list = try? JSONDecoder().decode([IperfTarget].self, from: favoritesData) { return list }
        return [config.iperfTarget].compactMap { $0 }
    }

    private var input: IperfInput? {
        guard var result = try? IperfInput(text) else { return nil }
        result.target.region = region.trimmingCharacters(in: .whitespacesAndNewlines)
        result.singleDirection = direction
        result.singleFamily = family
        return result
    }

    var body: some View {
        NavigationStack {
            Form {
                quickTest
                if !favorites.isEmpty {
                    Section("常用节点") {
                        ForEach(favorites) { target in
                            Button { select(target.applying(to: config)) } label: {
                                HStack {
                                    endpoint(target)
                                    Spacer()
                                    check(temporary == nil && config.service == .iperf && target.id == config.iperfTarget?.id)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .swipeActions(edge: .leading) {
                                Button("填入", systemImage: "pencil") { text = target.address; editing = true }
                            }
                        }.onDelete { offsets in
                            var list = favorites
                            list.remove(atOffsets: offsets)
                            favoritesData = try? JSONEncoder().encode(list)
                        }
                    }.listRowBackground(palette.panel)
                }
                Section("CNSpeed") {
                    service(.cnSpeed, title: "自动匹配")
                    NavigationLink {
                        CNSpeedOptions(config: config, select: select)
                    } label: {
                        HStack {
                            Text("地区与运营商").fixedSize()
                            Spacer()
                            Text(config.cnSummary ?? "选择").font(.subheadline).foregroundStyle(palette.muted)
                                .lineLimit(1).truncationMode(.middle)
                            check(temporary == nil && config.service == .cnSpeed && config.cnSummary != nil)
                        }
                    }
                }.listRowBackground(palette.panel)
                Section("CDN") {
                    NavigationLink {
                        AppleNodes(config: config, select: select)
                    } label: {
                        HStack {
                            Text(TestService.apple.rawValue)
                            Spacer()
                            let pins = config.networkFamilies.compactMap { config.appleNodes?[$0.rawValue] }
                            Text(pins.isEmpty ? "自动" : pins.count == 1 ? pins[0] : "已指定")
                                .font(.subheadline).foregroundStyle(palette.muted).lineLimit(1).truncationMode(.middle)
                            check(temporary == nil && config.service == .apple)
                        }
                    }
                    service(.cloudflare, title: TestService.cloudflare.rawValue)
                }.listRowBackground(palette.panel)
            }
            .scrollContentBackground(.hidden).background(palette.canvas)
            .listSectionSpacing(20).scrollDismissesKeyboard(.interactively)
            .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: input != nil)
            .navigationTitle("选择节点").navigationBarTitleDisplayMode(.inline)
            .alert("收藏节点", isPresented: $saving) {
                TextField("地区（选填）", text: $region)
                Button("取消", role: .cancel) { region = "" }
                Button("收藏") {
                    guard let input else { return }
                    favoritesData = try? JSONEncoder().encode([input.target] + favorites.filter { $0.id != input.target.id })
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }.tint(palette.text)
                }
            }
        }.tint(palette.down)
    }

    private var quickTest: some View {
        Section {
            HStack {
                TextField("地址、链接或 iperf3 命令", text: $text)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().focused($editing)
                    .submitLabel(.done).onSubmit { editing = false }
                    .onChange(of: text) { old, value in
                        let parsed = try? IperfInput(value)
                        if old.isEmpty || value.isEmpty || parsed?.singleDirection != nil || (try? IperfInput(old))?.singleDirection != nil {
                            direction = parsed?.singleDirection
                        }
                        region = favorites.first { $0.id == parsed?.target.id }?.region ?? ""
                    }
                if text.isEmpty {
                    PasteButton(payloadType: String.self) { values in text = values.first ?? "" }
                        .labelStyle(.iconOnly).buttonBorderShape(.circle).controlSize(.small)
                } else {
                    Button("清空", systemImage: "xmark.circle.fill") { text = ""; editing = true }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(palette.muted)
                }
            }
            if let input {
                Picker("本次测试", selection: $direction) {
                    Text("按设置").tag(nil as TestDirection?)
                    Text("单次下载").tag(TestDirection.download as TestDirection?)
                    Text("单次上传").tag(TestDirection.upload as TestDirection?)
                }.pickerStyle(.menu).tint(palette.muted)
                if direction != nil, config.selectedMode == .both, input.target.applying(to: config).fixedFamily == nil {
                    Picker("IP 版本", selection: $family) {
                        ForEach(IPFamily.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.menu).tint(palette.muted)
                }
                HStack(spacing: 8) {
                    Button { run(input) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill").font(.footnote)
                            Text("开始测速").fixedSize()
                            Spacer(minLength: 4)
                            Text(input.target.address).font(.footnote).foregroundStyle(palette.muted)
                                .lineLimit(1).truncationMode(.middle)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(palette.down)
                    let saved = favorites.contains { $0.id == input.target.id }
                    Button {
                        if saved {
                            favoritesData = try? JSONEncoder().encode(favorites.filter { $0.id != input.target.id })
                            region = ""
                        } else { editing = false; saving = true }
                    } label: {
                        Image(systemName: saved ? "star.fill" : "star").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(palette.down)
                        .accessibilityLabel(saved ? "取消收藏" : "收藏节点").help(saved ? "取消收藏" : "收藏节点")
                }
                .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 4))
            } else if let temporary, text.isEmpty {
                Button { text = temporary.target.address } label: { endpoint(temporary.target) }.buttonStyle(.plain)
            }
        } header: {
            Text(verbatim: "iperf3").textCase(nil)
        } footer: {
            if !text.isEmpty, input == nil, !editing { Text(inputError).foregroundStyle(.red) }
        }.listRowBackground(palette.panel)
    }

    private var inputError: String {
        do { _ = try IperfInput(text); return "" } catch { return error.localizedDescription }
    }

    private func endpoint(_ target: IperfTarget) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if !target.region.isEmpty { Text(target.region) }
            Text(target.address).font(target.region.isEmpty ? .body : .subheadline)
                .foregroundStyle(target.region.isEmpty ? palette.text : palette.muted)
        }
    }

    private func service(_ service: TestService, title: String) -> some View {
        let automatic = service != .cnSpeed || config.cnSummary == nil
        return Button {
            var updated = config
            updated.service = service
            if service == .cnSpeed {
                updated.cnSelection = nil
                updated.cnNodes = nil
            }
            select(updated)
        } label: {
            HStack {
                Text(title)
                Spacer()
                if service == .cloudflare { Text("自动").font(.subheadline).foregroundStyle(palette.muted) }
                check(temporary == nil && config.service == service && automatic)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func check(_ selected: Bool) -> some View {
        if selected { Image(systemName: "checkmark").foregroundStyle(palette.down).accessibilityLabel("已选中") }
    }
}

private struct AppleNodes: View {
    @Environment(\.dashboard) private var palette
    @State private var pins: [String: String]
    @State private var reload = 0
    @State private var expanded = false
    let config: SpeedTestConfiguration
    let select: (SpeedTestConfiguration) -> Void

    init(config: SpeedTestConfiguration, select: @escaping (SpeedTestConfiguration) -> Void) {
        self.config = config
        self.select = select
        _pins = State(initialValue: config.appleNodes ?? [:])
    }

    var body: some View {
        List {
            ForEach(config.networkFamilies) { family in
                AppleAddressSection(family: family, reload: reload, expanded: expanded, selection: $pins[family.rawValue])
            }
            if !expanded {
                Section {
                    Button { expanded = true } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("查找更多节点").foregroundStyle(palette.down)
                            Text("Cloudflare DNS").font(.footnote).foregroundStyle(palette.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.listRowBackground(palette.panel)
            }
        }
        .scrollContentBackground(.hidden).background(palette.canvas)
        .navigationTitle(TestService.apple.rawValue).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("刷新节点", systemImage: "arrow.clockwise") { reload += 1 }.help("刷新节点")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("完成", systemImage: "checkmark") { select(config.selectingApple(pins)) }.tint(palette.down)
            }
        }
    }
}

private struct AppleAddressSection: View {
    @Environment(\.dashboard) private var palette
    let family: IPFamily
    let reload: Int
    let expanded: Bool
    @Binding var selection: String?
    @State private var records = [String]()
    @State private var timings = [String: String]()
    @State private var extra: [String]?
    @State private var extraError: String?
    @State private var failure: String?
    @State private var editing = false
    @State private var input = ""

    private var addresses: [String] {
        let list = records + (extra ?? []).filter { !records.contains($0) }
        if let selection, !list.contains(selection) { return [selection] + list }
        return list
    }

    var body: some View {
        Section {
            Button { selection = nil } label: {
                HStack { Text("自动匹配"); Spacer(); mark(selection == nil) }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            ForEach(addresses, id: \.self) { ip in
                Button { selection = ip } label: {
                    HStack {
                        AppleNodeLabel(ip: ip)
                        Spacer(minLength: 6)
                        if records.contains(ip) {
                            Text(timings[ip] ?? "测量中").font(.footnote.monospacedDigit())
                                .foregroundStyle(palette.muted).fixedSize()
                        } else {
                            AppleProbe(ip: ip, family: family, reload: reload)
                        }
                        mark(selection == ip)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if let failure {
                Text(failure).font(.subheadline).foregroundStyle(palette.muted)
            } else if records.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            }
            if expanded {
                if let extraError {
                    Text(extraError).font(.subheadline).foregroundStyle(palette.muted)
                } else if let extra {
                    if extra.allSatisfy(records.contains) { Text("没有更多节点").font(.subheadline).foregroundStyle(palette.muted) }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            Button("手动输入 IP", systemImage: "plus") { input = ""; editing = true }
                .foregroundStyle(palette.down)
                .alert("输入 \(family.rawValue) 地址", isPresented: $editing) {
                    TextField(family.rawValue, text: $input).keyboardType(.asciiCapable)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("取消", role: .cancel) {}
                    Button("选用") { selection = family.normalizedIP(input) }.disabled(family.normalizedIP(input) == nil)
                }
        } header: {
            HStack { Text(family.rawValue); Spacer(); Text("HTTPS") }.textCase(nil)
        }.listRowBackground(palette.panel)
        .task(id: expanded ? reload : nil) {
            guard expanded else { return }
            extra = nil
            extraError = nil
            do {
                let result = try await AppleDiscovery.addresses(for: family, via: .cloudflare)
                try Task.checkCancellation()
                extra = result
            } catch { if !Task.isCancelled { extraError = error.localizedDescription } }
        }
        .task(id: reload) {
            records = []
            timings = [:]
            failure = nil
            do {
                _ = try await AppleDiscovery.discover(for: family, report: { update in
                    guard !Task.isCancelled else { return }
                    switch update {
                    case .candidates(let ips):
                        records = ips
                        timings = [:]
                    case .measured(let ip, let ms):
                        timings[ip] = ms.map { String(format: "%.0f ms", $0) } ?? "不可用"
                    }
                })
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }

    private func mark(_ selected: Bool) -> some View {
        Image(systemName: "checkmark").foregroundStyle(palette.down).opacity(selected ? 1 : 0)
            .accessibilityLabel("已选中").accessibilityHidden(!selected)
    }
}

private struct AppleNodeLabel: View {
    @Environment(\.dashboard) private var palette
    let ip: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: ip).font(.subheadline.monospacedDigit())
            if let info = NodeLocation.lookup(ip) {
                Text(verbatim: info.label)
                    .font(.footnote).foregroundStyle(palette.muted)
            }
        }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
}

private struct AppleProbe: View {
    @Environment(\.dashboard) private var palette
    let ip: String
    let family: IPFamily
    let reload: Int
    @State private var latency: String?

    var body: some View {
        Text(latency ?? "测量中").font(.footnote.monospacedDigit()).foregroundStyle(palette.muted).fixedSize()
            .task(id: reload) {
                latency = nil
                let endpoint = CDNEndpoint.apple
                do {
                    let node = try endpoint.target(family: family, ip: ip)
                    let result = try await endpoint.probeNode(node)
                    try Task.checkCancellation()
                    latency = String(format: "%.0f ms", result.ms)
                } catch { if !Task.isCancelled { latency = "不可用" } }
            }
    }
}

private struct CNSpeedOptions: View {
    @Environment(\.dashboard) private var palette
    @State private var draft: SpeedTestConfiguration
    let select: (SpeedTestConfiguration) -> Void

    init(config: SpeedTestConfiguration, select: @escaping (SpeedTestConfiguration) -> Void) {
        _draft = State(initialValue: config.selectingCNSpeed(config.cnSelection ?? CNSpeedSelection()))
        self.select = select
    }

    private var selection: Binding<CNSpeedSelection> {
        Binding(get: { draft.cnSelection ?? CNSpeedSelection() }, set: { draft = draft.selectingCNSpeed($0) })
    }

    var body: some View {
        Form {
            Section {
                Picker("省级地区", selection: selection.province) {
                    Text("自动").tag("")
                    ForEach(CNSpeedSelection.provinces, id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.navigationLink)
                Picker("运营商", selection: selection.carrier) {
                    Text("自动").tag("")
                    ForEach(CNSpeedSelection.carriers, id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.menu)
            }.listRowBackground(palette.panel)
            Section("指定节点") {
                ForEach(draft.networkFamilies) { family in
                    NavigationLink {
                        CNSpeedNodes(family: family, selection: draft.cnSelection, selected: draft.cnNodes?[family.rawValue]) { node in
                            var pins = draft.cnNodes ?? [:]
                            pins[family.rawValue] = node?.authority
                            draft.cnNodes = pins.isEmpty ? nil : pins
                        }
                    } label: {
                        LabeledContent(family.rawValue, value: draft.cnNodes?[family.rawValue] ?? "自动")
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }.listRowBackground(palette.panel)
        }
        .scrollContentBackground(.hidden).background(palette.canvas)
        .navigationTitle("CNSpeed").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成", systemImage: "checkmark") { select(draft) }
            }
        }
    }
}

private struct CNSpeedNodes: View {
    @Environment(\.dashboard) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var nodes = [SpeedNode]()
    @State private var stage = "连接控制服务"
    @State private var failure: String?
    @State private var reload = 0
    let family: IPFamily
    let selection: CNSpeedSelection?
    let selected: String?
    let choose: (SpeedNode?) -> Void

    var body: some View {
        List {
            Section {
                Button { choose(nil); dismiss() } label: {
                    HStack { Text("自动匹配"); Spacer(); if selected == nil { Image(systemName: "checkmark") } }
                }
            }.listRowBackground(palette.panel)
            Section {
                if let failure {
                    Text(failure).foregroundStyle(palette.muted)
                    Button("重试") { reload += 1 }
                } else if nodes.isEmpty {
                    HStack { ProgressView(); Text(stage).foregroundStyle(palette.muted) }
                        .frame(maxWidth: .infinity)
                }
                ForEach(nodes) { node in
                    Button { choose(node); dismiss() } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(node.nodeLabel(for: .cnSpeed))
                                Text(node.authority).font(.subheadline.monospacedDigit()).foregroundStyle(palette.muted)
                            }
                            Spacer()
                            if selected == node.authority { Image(systemName: "checkmark").foregroundStyle(palette.down) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.listRowBackground(palette.panel)
        }
        .scrollContentBackground(.hidden).background(palette.canvas)
        .navigationTitle("\(family.rawValue) 节点")
        .task(id: reload) {
            failure = nil
            do {
                let (_, matches) = try await ControlAPIClient().discover(family, selection: selection,
                    progress: { value in if !Task.isCancelled { stage = value } })
                try Task.checkCancellation()
                nodes = try selection?.matching(matches) ?? matches
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}
