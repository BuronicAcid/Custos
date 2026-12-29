import SwiftUI

private enum ModChange: Sendable {
    case install, remove, toggle(Bool)

    func apply(_ item: ModItem, instance: String) throws {
        var query: [String: Any] = ["instance": instance, "mod": item.modId]
        switch self {
        case .install:
            query["op"] = "catalog_install"
            query["key"] = item.key
            query["version"] = item.version
            query["replace"] = item.digest
            _ = try Library.request(query, as: Package.self)
        case .remove:
            query["op"] = "remove_mod"
            _ = try Library.request(query, as: Instance.self)
        case .toggle(let value):
            query["op"] = "toggle"
            query["enabled"] = value
            _ = try Library.request(query, as: Instance.self)
        }
    }
}

private enum Palette {
    static let action = Color(red: 0.27, green: 0.34, blue: 0.78)
    #if os(macOS)
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.62, green: 0.70, blue: 1, alpha: 1)
            : NSColor(red: 0.26, green: 0.32, blue: 0.76, alpha: 1)
    })
    static let backdrop = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    #else
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.62, green: 0.70, blue: 1, alpha: 1)
            : UIColor(red: 0.26, green: 0.32, blue: 0.76, alpha: 1)
    })
    static let backdrop = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    #endif
}

struct ModManager: View {
    @Bindable var browser: ModBrowser
    let instances: [Instance]
    @Binding var instanceID: String
    let importFile: (Bool) -> Void
    let updated: () throws -> Void
    @State private var pending: String?
    @FocusState private var enteringQuery: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    private var current: Instance? { instances.first { $0.id == instanceID } }
    private var instanceName: String { current?.name ?? "未选择实例" }
    private var results: ModResults { browser.results }
    private var request: ModRequest { browser.request(instanceID) }
    private var showPager: Bool {
        #if os(macOS)
        // The Mac search field can receive focus automatically when opening
        // the inspector. Paging is still available with a hardware keyboard.
        results.pages > 1
        #else
        results.pages > 1 && !enteringQuery
        #endif
    }
    private var filtered: Bool {
        !browser.search.isEmpty || (browser.online ? browser.source != "all" : browser.filter != "all")
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    instanceBar.id("start")
                    controls
                    if browser.online && !browser.failedSources.isEmpty {
                        Label(browser.failedSources.joined(separator: "、") + " 刷新失败。已保留可用的目录。", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                    if results.items.isEmpty {
                        emptyView
                    } else {
                        LazyVGrid(columns: [GridItem(textSize.isAccessibilitySize ? .flexible(minimum: 0) :
                            .adaptive(minimum: 282, maximum: 530), spacing: 14, alignment: .top)],
                                  alignment: .leading, spacing: 12) {
                            ForEach(results.items) { item in
                                ModTile(item: item, online: browser.online, busy: pending == item.key,
                                        selected: browser.selected?.key == item.key,
                                        open: { browser.selected = item },
                                        toggle: { perform(.toggle($0), item) })
                                    .contextMenu {
                                        Button("查看详情", systemImage: "info.circle") { browser.selected = item }
                                        if let enabled = item.enabled, !browser.online {
                                            Button(enabled ? "停用模组" : "启用模组",
                                                   systemImage: enabled ? "pause.circle" : "play.circle") {
                                                perform(.toggle(!enabled), item)
                                            }
                                        }
                                        if let url = item.website { ShareLink(item: url) }
                                    }
                            }
                        }
                        .disabled(pending != nil || browser.reading)
                    }
                }
                .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 20)
                .frame(maxWidth: 1440, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            #if os(iOS) && targetEnvironment(simulator)
            .onScrollPhaseChange { _, phase in
                if Library.catalogTest && ProcessInfo.processInfo.arguments.contains("-CustosScrollProbe") {
                    CatalogScrollProbe.shared.update(phase)
                }
            }
            #endif
            #if os(iOS)
            .refreshable {
                if browser.online { await browser.refresh(results.sources)?.value }
                else { browser.revision += 1 }
            }
            #endif
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showPager { pager }
            }
            .onChange(of: browser.page) { _, _ in
                if pending == nil { browser.selected = nil }
                scroll.scrollTo("start", anchor: .top)
            }
            .onChange(of: browser.online) { _, _ in
                browser.reset()
                browser.selected = nil
                scroll.scrollTo("start", anchor: .top)
            }
            .onChange(of: browser.source) { _, _ in browser.page = 1; browser.selected = nil }
            .onChange(of: browser.filter) { _, _ in browser.page = 1; browser.selected = nil }
            .onChange(of: browser.search) { _, _ in
                browser.page = 1
                if pending == nil { browser.selected = nil }
                scroll.scrollTo("start", anchor: .top)
            }
            .onChange(of: instanceID) { _, _ in browser.page = 1; browser.selected = nil }
        }
        .background(Palette.backdrop)
        .navigationTitle("模组")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .tint(Palette.accent)
        .task(id: request) {
            let r = request
            await browser.load(r)
        }
        #if os(macOS)
        .inspector(isPresented: Binding(get: { browser.selected != nil }, set: {
            if !$0 && pending == nil { browser.selected = nil }
        })) {
            if let item = browser.selected {
                info(item).inspectorColumnWidth(min: 320, ideal: 400, max: 540)
            }
        }
        #else
        .sheet(item: $browser.selected) { info($0).interactiveDismissDisabled(pending != nil) }
        #endif
        .alert("模组操作失败", isPresented: errorBinding(inSheet: false)) {
            Button("好") { browser.failure = nil }
        } message: { Text(browser.failure ?? "") }
    }

    private func info(_ item: ModItem) -> some View {
        ModInfo(item: item, instance: current?.name, busy: pending != nil,
                close: { browser.selected = nil }, perform: { perform($0, item) })
            .id(item.key)
            .alert("模组操作失败", isPresented: errorBinding(inSheet: true)) {
                Button("好") { browser.failure = nil }
            } message: { Text(browser.failure ?? "") }
    }

    private func errorBinding(inSheet: Bool) -> Binding<Bool> {
        Binding(get: { browser.failure != nil && (browser.selected != nil) == inSheet },
                set: { if !$0 { browser.failure = nil } })
    }

    private func perform(_ change: ModChange, _ item: ModItem) {
        guard pending == nil, let id = current?.id else { return }
        pending = item.key
        Task {
            defer { pending = nil }
            do {
                try await Task.detached(priority: .userInitiated) { try change.apply(item, instance: id) }.value
                browser.selected = nil
                try updated()
            } catch { browser.failure = error.localizedDescription }
        }
    }

    private var instanceBar: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.24)).rotationEffect(.degrees(-14)).offset(x: -5)
                RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.94))
                Image(systemName: "suit.spade.fill").font(.system(size: 22, weight: .bold)).foregroundStyle(Color.indigo)
            }.frame(width: 33, height: 43).padding(.leading, 6).accessibilityHidden(true)
                .opacity(textSize.isAccessibilitySize ? 0 : 1)
                .frame(width: textSize.isAccessibilitySize ? 0 : nil)
            VStack(alignment: .leading, spacing: 5) {
                if instances.isEmpty {
                    Text("尚未创建实例").font(.headline)
                    Text("可先浏览目录，在游戏库创建实例后安装").font(.caption)
                } else {
                    Menu {
                        ForEach(instances) { inst in
                            Button {
                                instanceID = inst.id
                            } label: {
                                if inst.id == instanceID { Label(inst.name, systemImage: "checkmark") }
                                else { Text(inst.name) }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(instanceName).font(.headline).lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption.bold())
                        }
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("切换实例，当前为\(instanceName)")
                    .accessibilityIdentifier("modInstance")
                    ViewThatFits(in: .horizontal) {
                        Text("已启用 \(results.enabledCount)   /   已安装 \(results.installedCount)").fixedSize()
                        VStack(alignment: .leading) {
                            Text("已启用 \(results.enabledCount)")
                            Text("已安装 \(results.installedCount)")
                        }
                    }
                    .font(.subheadline).monospacedDigit().opacity(0.95)
                }
            }
            Spacer(minLength: 2)
            if current != nil {
                Menu {
                    Button("导入 ZIP", systemImage: "doc.zipper") { importFile(false) }
                    Button("导入文件夹", systemImage: "folder") { importFile(true) }
                } label: {
                    Label("导入", systemImage: "plus").font(.subheadline.bold())
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding(.horizontal, 12).frame(minHeight: 40)
                        .background(.white.opacity(0.18), in: Capsule())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityIdentifier("modImport")
            }
        }
        .foregroundStyle(.white).tint(.white)
        .padding(16)
        .background(LinearGradient(colors: [Color(red:0.16,green:0.23,blue:0.57), Color(red:0.31,green:0.38,blue:0.86)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 19, style: .continuous))
    }

    private var controls: some View {
        VStack(spacing: 12) {
            Picker("模组库", selection: $browser.online) {
                Text("已安装").tag(false)
                Text("在线目录").tag(true)
            }.labelsHidden().pickerStyle(.segmented).accessibilityIdentifier("modScope")
            HStack(spacing: 9) {
                Button { enteringQuery = true } label: {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel("搜索模组")
                .keyboardShortcut("f", modifiers: .command)
                TextField("搜索名称、作者或类别", text: $browser.search)
                    .textFieldStyle(.plain).focused($enteringQuery)
                    .autocorrectionDisabled().onSubmit { enteringQuery = false }
                    .accessibilityIdentifier("modSearch")
                if !browser.search.isEmpty {
                    Button { browser.search = ""; enteringQuery = false } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 13).frame(minHeight: 40)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 10) {
                if browser.online {
                    Menu {
                        Picker("目录来源", selection: $browser.source) {
                            Text("全部来源").tag("all")
                            ForEach(results.sources) { s in Text("\(s.name) · \(s.count)").tag(s.id) }
                        }
                    } label: {
                        Label(results.sources.first(where: { $0.id == browser.source })?.name ?? "全部来源",
                              systemImage: "line.3.horizontal.decrease.circle").lineLimit(1)
                    }.menuStyle(.borderlessButton).fixedSize(horizontal: true, vertical: true)
                        .accessibilityIdentifier("modSources")
                } else {
                    Menu {
                        Picker("启用状态", selection: $browser.filter) {
                            Text("全部模组").tag("all")
                            Text("已启用").tag("enabled")
                            Text("已停用").tag("disabled")
                        }
                    } label: {
                        Label(["enabled":"已启用","disabled":"已停用"][browser.filter] ?? "全部模组",
                              systemImage: "line.3.horizontal.decrease.circle")
                    }.menuStyle(.borderlessButton).fixedSize()
                }
                Spacer(minLength: 0)
                Text("\(results.total) 个").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                if browser.online {
                    if browser.refreshing { ProgressView().controlSize(.small) }
                    else {
                        Button { _ = browser.refresh(results.sources) } label: {
                            Image(systemName: "arrow.clockwise").frame(minWidth: 30, minHeight: 28)
                        }
                        .buttonStyle(.plain).accessibilityLabel("刷新全部来源").accessibilityIdentifier("modRefresh")
                        .keyboardShortcut("r", modifiers: .command)
                    }
                }
            }
            .frame(minHeight: 28)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }

    private var pager: some View {
        HStack {
            Button { browser.page -= 1 } label: { Label("上一页", systemImage: "chevron.left").frame(minHeight: 38) }
                .accessibilityIdentifier("previousPage").disabled(browser.page <= 1 || browser.reading)
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Spacer()
            Menu {
                Picker("跳转到", selection: $browser.page) {
                    ForEach(1...results.pages, id: \.self) { n in Text("第 \(n) 页").tag(n) }
                }
            } label: {
                Text("\(results.page) / \(results.pages)").monospacedDigit().fontWeight(.semibold).frame(minHeight: 38)
            }
            .menuStyle(.borderlessButton).fixedSize().accessibilityIdentifier("pageNumber")
            Spacer()
            Button { browser.page += 1 } label: {
                HStack(spacing: 5) { Text("下一页"); Image(systemName: "chevron.right") }.frame(minHeight: 38)
            }.accessibilityIdentifier("nextPage").disabled(browser.page >= results.pages || browser.reading)
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
        }
        .buttonStyle(.borderless)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 24).padding(.vertical, 5)
        .background(.regularMaterial).overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder private var emptyView: some View {
        if browser.reading || browser.refreshing {
            ProgressView("正在载入模组…").frame(maxWidth: .infinity, minHeight: 150)
        } else if filtered {
            ContentUnavailableView {
                Label("没有匹配的模组", systemImage: "magnifyingglass")
            } actions: {
                Button("清除筛选") { browser.reset(); browser.source = "all" }
            }
        } else if browser.online {
            ContentUnavailableView {
                Label("暂时无法载入目录", systemImage: "wifi.exclamationmark")
            } actions: { Button("重新载入") { browser.refresh(results.sources) } }
        } else {
            ContentUnavailableView {
                Label("尚未安装模组", systemImage: "square.stack.3d.up")
            } actions: { Button("浏览在线目录") { browser.online = true } }
        }
    }
}
private struct ModTile: View {
    let item: ModItem
    let online: Bool
    let busy: Bool
    let selected: Bool
    let open: () -> Void
    let toggle: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    private var byline: String {
        [item.author, item.release].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var spokenStatus: String {
        guard let enabled = item.enabled else { return item.sourceLabel }
        return item.sourceLabel + (enabled ? "，已启用" : "，已停用")
    }

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) :
            AnyLayout(HStackLayout(spacing: 10))
        layout {
            Button(action: open) {
                HStack(alignment: .center, spacing: 13) {
                    ModThumbnail(item: item, size: online ? 68 : 54)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.headline).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                        Text(byline)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(textSize.isAccessibilitySize ? 2 : 1)
                        if online {
                            HStack(spacing: 6) {
                                Text(item.sourceLabel).font(.caption2.bold()).foregroundStyle(Palette.accent)
                                    .padding(.horizontal, 6).padding(.vertical, 3).background(Palette.accent.opacity(0.11), in: Capsule())
                                    .layoutPriority(1)
                                if item.enabled != nil {
                                    Label("已安装", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                                } else if let label = item.categories.first { Text(label).foregroundStyle(.secondary) }
                            }.font(.caption2).lineLimit(1)
                        } else {
                            Text(item.enabled == true ? "已启用" : "已停用")
                                .font(.caption2).foregroundStyle(item.enabled == true ? Palette.accent : Color.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if online { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel([item.name,item.author,item.release].filter { !$0.isEmpty }.joined(separator: "，"))
            .accessibilityValue(spokenStatus)
            .accessibilityHint("查看模组详情")
            .accessibilityIdentifier("modTile-" + item.key)
            if busy {
                ProgressView().controlSize(.small)
            } else if !online {
                Toggle("启用 \(item.name)", isOn: Binding(get: { item.enabled == true }, set: toggle))
                    .labelsHidden().toggleStyle(.switch).tint(Palette.action)
                    .accessibilityIdentifier("modToggle-" + item.modId)
            }
        }
        .padding(13).frame(maxWidth: .infinity)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(selected ? Palette.accent : Color.primary.opacity(0.08),
                              lineWidth: selected ? 2 : 0.7)
        }
    }
}

private struct ModInfo: View {
    let item: ModItem
    let instance: String?
    let busy: Bool
    let close: () -> Void
    let perform: (ModChange) -> Void
    @State private var confirmRemove = false
    @State private var confirmReplace = false
    @Environment(\.colorScheme) private var colorScheme
    private var detailText: Color {
        #if os(macOS)
        // The native inspector can use a different vibrancy material from
        // the list. Supply a solid label colour against our opaque backdrop.
        colorScheme == .dark ? Color(white: 0.94) : Color(white: 0.10)
        #else
        .primary
        #endif
    }
    private var local: Bool { item.key.hasPrefix("local:") }
    private var target: String { instance ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("模组详情").font(.headline).foregroundStyle(detailText)
                Spacer()
                Button("完成", action: close).disabled(busy).keyboardShortcut(.cancelAction)
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 18) {
                        ModThumbnail(item: item, size: 88)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.name).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                            if !item.author.isEmpty { Text(item.author).foregroundStyle(.secondary) }
                            Text(item.sourceLabel).font(.caption.bold()).foregroundStyle(Palette.accent)
                        }
                    }
                    if !item.description.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("简介").font(.headline)
                            Text(item.description).font(.body).lineSpacing(3).textSelection(.enabled)
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        info("版本", item.release)
                        info("模组 ID", item.modId)
                        if !local { info("已安装版本", item.installedVersion) }
                        info("类别", item.categories.joined(separator: " · "))
                        info("依赖", item.dependencies.joined(separator: "\n"))
                        info("更新", item.updated)
                        if let bytes = item.bytes { info("大小", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
                        if let count = item.downloads { info("本版本下载", count.formatted()) }
                        if local { info("内容摘要", String(item.digest.prefix(12))) }
                    }
                    .padding(16).background(Palette.surface, in: RoundedRectangle(cornerRadius: 15))
                    if let link = item.website {
                        Link(destination: link) { Label("打开项目主页", systemImage: "arrow.up.right.square") }
                            .foregroundStyle(Palette.accent)
                    }
                    if item.source == "ledger" && !local {
                        Text("此来源下载仓库的默认分支，可能包含开发中的内容。").font(.footnote).foregroundStyle(.secondary)
                    }
                    if !local {
                        Text("请仅安装信任的模组。依赖需另行安装。").font(.footnote).foregroundStyle(.secondary)
                    }
                }.foregroundStyle(detailText).frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            Divider()
            actions.padding(16)
        }
        .background(Palette.backdrop)
        .tint(Palette.accent)
        .confirmationDialog("从「\(target)」移除 \(item.name)？", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("移除模组", role: .destructive) { perform(.remove) }
        }
        .confirmationDialog("用所选版本替换「\(target)」中的 \(item.name)？", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("替换版本") { perform(.install) }
        }
        #if os(iOS)
        .presentationDragIndicator(.visible)
        #endif
    }

    @ViewBuilder private func info(_ label: String, _ value: String) -> some View {
        if !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 0)
                Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
            }.font(.subheadline)
        }
    }

    @ViewBuilder var actions: some View {
        if busy {
            HStack { ProgressView().controlSize(.small); Text(local ? "正在更新…" : "正在下载并校验…") }
                .frame(maxWidth: .infinity, minHeight: 40)
        } else if let enabled = item.enabled, local {
            HStack {
                Button("移除", role: .destructive) { confirmRemove = true }.accessibilityIdentifier("modRemove")
                Spacer()
                Button(enabled ? "停用模组" : "启用模组") { perform(.toggle(!enabled)) }
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(Palette.action).accessibilityIdentifier("modDetailToggle")
            }
        } else if instance != nil {
            Button {
                if item.enabled != nil { confirmReplace = true } else { perform(.install) }
            } label: {
                Label(item.enabled == nil ? "安装到「\(target)」" : "替换「\(target)」中的版本",
                      systemImage: "arrow.down.circle").lineLimit(2).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).tint(Palette.action).accessibilityIdentifier("modInstall")
        } else {
            Text("请先在游戏库创建实例").font(.callout).foregroundStyle(.secondary)
        }
    }
}
