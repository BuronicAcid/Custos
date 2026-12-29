import SwiftUI
import UniformTypeIdentifiers

struct Launcher: View {
    @AppStorage("CustosShowExit") private var showExit = true
    let start: (Launch) throws -> Void
    @State private var catalog = Catalog()
    @State private var instanceID = Library.catalogTest ? "" :
        (UserDefaults.standard.string(forKey: "CustosSelectedInstance") ?? "")
    @State private var gameID = ""
    @State private var name = ""
    @State private var picker = false
    @State private var operation = ""
    @State private var folder = false
    @State private var working = false
    @State private var error = ""
    @State private var log = ""
    @State private var showLog = false
    private var instance: Instance? { catalog.instances.first { $0.id == instanceID } }

    enum Page: String, CaseIterable, Identifiable {
        case instances = "实例", games = "游戏库", mods = "模组", packs = "整合包"
        var id: Self { self }
        var icon: String {
            switch self {
            case .instances: return "play.rectangle"
            case .games: return "books.vertical"
            case .mods: return "puzzlepiece.extension"
            case .packs: return "shippingbox"
            }
        }
    }
    @State private var page: Page = Library.catalogTest ? .mods : (SteamStore.openLogin ? .games : .instances)
    @State private var modBrowser = ModBrowser()
    @State private var packs: [URL] = []
    @State private var packName = ""
    @State private var rename = ""
    @State private var showConfirmation = false
    @State private var actionTitle = ""
    @State private var confirmedAction: (() -> Void)?
    @State private var cacheStatus = ""
    #if os(macOS)
    @State private var isDropping = false
    #endif

    var body: some View {
        Group {
            #if os(macOS)
            NavigationSplitView {
                List(Page.allCases, selection: $page) { item in
                    Label(item.rawValue, systemImage:item.icon).tag(item)
                }.navigationTitle("Custos").navigationSplitViewColumnWidth(min: 145, ideal: 185, max: 260)
            } detail: { content(page) }
            .dropDestination(for: URL.self) { urls, _ in
                guard urls.count == 1, let url = urls.first, url.isFileURL, !working else { return false }
                let op: String
                switch url.pathExtension.lowercased() {
                case "love", "exe": op = "import_game"
                case "custospack": op = "store_pack"
                case "zip": op = page == .games ? "import_game" : "install"
                default:
                    guard url.hasDirectoryPath else { return false }
                    op = "install"
                }
                let id = instanceID
                if op == "install" {
                    guard let instance else { error = "请先在游戏库创建实例。"; return false }
                    confirm("将「\(url.lastPathComponent)」装入「\(instance.name)」？同名模组将被替换。") {
                        importItem(url, operation: op, instance: id)
                    }
                } else { importItem(url, operation: op, instance: id) }
                return true
            } isTargeted: { isDropping = $0 }
            .overlay {
                if isDropping {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor, lineWidth: 3)
                        .padding(8).allowsHitTesting(false)
                }
            }
            #else
            TabView(selection:$page) {
                ForEach(Page.allCases) { item in
                    NavigationStack { content(item) }
                        .tabItem { Label(item.rawValue,systemImage:item.icon) }.tag(item)
                }
            }.tabViewStyle(.sidebarAdaptable)
            #endif
        }
        .onChange(of: instanceID) { _, id in
            guard !Library.catalogTest else { return }
            UserDefaults.standard.set(id, forKey: "CustosSelectedInstance")
        }
        .disabled(working)
        .overlay { if working { ProgressView().padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)) } }
        .confirmationDialog(actionTitle,isPresented:$showConfirmation,titleVisibility:.visible) {
            Button("确认",role:.destructive) { let action=confirmedAction; confirmedAction=nil; action?() }
        }
            .task {
                if !Library.catalogTest { SteamStore.shared.start() }
                do { try reload() } catch { self.error = error.localizedDescription }
            }
            .onChange(of: SteamStore.shared.state.game) { _, id in
                guard let id else { return }
                do {
                    try reload()
                    if catalog.games.contains(where: { $0.id == id }) { gameID = id }
                } catch { self.error = error.localizedDescription }
            }
            .alert("操作失败", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) { Button("好") {} } message: { Text(error) }
            .sheet(isPresented: $showLog) {
                VStack(alignment: .leading) {
                    HStack { Text("运行日志").font(.headline); Spacer(); Button("完成") { showLog = false } }
                    ScrollView { Text(log.isEmpty ? "还没有运行记录" : log).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                }.padding()
            }
            .fileImporter(isPresented: $picker, allowedContentTypes: folder ? [.folder] : [.data]) { result in
                guard case let .success(url) = result else { return }
                importItem(url, operation: operation, instance: instanceID)
            }
    }
    private func importItem(_ url: URL, operation op: String, instance id: String) {
        perform {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            switch op {
            case "store_pack":
                let dir = Exchange.packs
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try Library.validatePack(url)
                let file = dir.appendingPathComponent(UUID().uuidString + " " + url.deletingPathExtension().lastPathComponent + ".custospack")
                try FileManager.default.copyItem(at: url, to: file)
                return { page = .packs }
            case "import_game":
                let game = try Library.request(["op": op, "path": url.path], as: Game.self)
                return { gameID = game.id; page = .games }
            default:
                _ = try Library.request(["op": op, "instance": id, "path": url.path], as: Instance.self)
                return {}
            }
        }
    }
    private func select(_ op: String, folder: Bool = false) { operation = op; self.folder = folder; picker = true }
    private func reload() throws {
        try FileManager.default.createDirectory(at:Exchange.packs,withIntermediateDirectories:true)
        packs = try Exchange.list(Exchange.packs,ext:"custospack")
        catalog = try Library.request(["op":"list"], as: Catalog.self)
        modBrowser.revision += 1
        if !catalog.games.contains(where: { $0.id == gameID }) { gameID = catalog.games.first?.id ?? "" }
        if !catalog.instances.contains(where: { $0.id == instanceID }) { instanceID = catalog.instances.first?.id ?? "" }
    }
    private func perform(_ work: @escaping () throws -> (() throws -> Void)) {
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work() }
            DispatchQueue.main.async {
                defer { working = false }
                do { let finish = try result.get(); try finish(); try reload() }
                catch { self.error = error.localizedDescription }
            }
        }
    }
    private func mutate(_ q: [String: Any]) {
        perform { let item = try Library.request(q, as: Instance.self); return { instanceID = item.id } }
    }
    private func create() {
        let paths = (try? FileManager.default.contentsOfDirectory(at: Library.presets, includingPropertiesForKeys: nil)) ?? []
        var command: [String:Any] = ["op":"create","name":name,"game":gameID,"presets":paths.map(\.path)]
        #if os(iOS)
        command["desktopControls"] = true
        #endif
        perform {
            let instance = try Library.request(command, as: Instance.self)
            return { instanceID = instance.id; page = .instances; name = "" }
        }
    }
    private func launch() {
        let id = instanceID
        perform {
            let plan = try Library.request(["op":"launch","instance":id,"platformPreset":Library.presets.appendingPathComponent("CustosPlatform").path], as: Launch.self)
            return { try start(plan) }
        }
    }
    private func logs() {
        let id = instanceID
        perform {
            let text = try Library.request(["op":"logs","instance":id], as: String.self)
            return { log = text; showLog = true }
        }
    }
}

private extension Launcher {
    func confirm(_ title: String, _ action: @escaping () -> Void) {
        actionTitle=title; confirmedAction=action; showConfirmation=true
    }

    @ViewBuilder var selector: some View {
        if !catalog.instances.isEmpty {
            Picker("当前实例",selection:$instanceID) {
                ForEach(catalog.instances) { Text($0.name).tag($0.id) }
            }.accessibilityIdentifier("instancePicker")
        }
    }

    @ViewBuilder func content(_ item: Page) -> some View {
        if item == .mods {
            ModManager(browser: modBrowser, instances: catalog.instances, instanceID: $instanceID,
                       importFile: { select("install", folder: $0) }, updated: reload)
        } else {
            Form {
                switch item {
                case .instances: instancesPage
                case .games: gamesPage
                case .packs: packsPage
                case .mods: EmptyView()
                }
            }.formStyle(.grouped).navigationTitle(item.rawValue)
        }
    }

    @ViewBuilder var instancesPage: some View {
        if let instance {
            Section {
                selector
                LabeledContent("游戏版本",value:catalog.games.first(where:{$0.id==instance.game})?.version ?? instance.game)
                Button("启动游戏",systemImage:"play.fill") { launch() }.accessibilityIdentifier("launchGame")
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .keyboardShortcut(.return, modifiers: .command)
                Button("管理模组", systemImage: "puzzlepiece.extension") { page = .mods }
                Button("查看运行日志", systemImage: "doc.text.magnifyingglass") { logs() }
                Button("导入存档文件夹", systemImage: "folder.badge.plus") { select("import_slot",folder:true) }
                #if os(macOS)
                Button("在 Finder 中显示存档", systemImage: "folder") {
                    NSWorkspace.shared.open(Library.root.appendingPathComponent("instances/\(instance.id)/save"))
                }
                #endif
            }
            #if os(iOS)
            Section("操作与触感") {
                Toggle("显示游戏退出按钮", isOn:$showExit)
                Toggle("移动拖放操作",isOn:Binding(get:{instance.mods["SilkTouch"]?.enabled == true},set:{ enabled in
                    if instance.mods["SilkTouch"] == nil && enabled {
                        mutate(["op":"install","instance":instance.id,"path":Library.presets.appendingPathComponent("SilkTouch").path])
                    } else { mutate(["op":"toggle","instance":instance.id,"mod":"SilkTouch","enabled":enabled]) }
                }))
                Text(instance.mods["SilkTouch"]?.enabled == true ? "拖动商品到持有区购买。" : "使用 Steam 版点选和商店按钮。").font(.caption)
                Toggle("iPhone 触感反馈",isOn:Binding(get:{instance.haptics ?? true},set:{ mutate(["op":"haptics","instance":instance.id,"enabled":$0]) }))
            }
            #endif
            Section("管理实例") {
                TextField("新的实例名称",text:$rename)
                Button("重命名") { mutate(["op":"rename","instance":instance.id,"name":rename]) }.disabled(rename.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Button("复制实例") { mutate(["op":"clone","instance":instance.id,"name":instance.name + " 副本"]) }
                Button("删除实例",role:.destructive) {
                    confirm("删除「\(instance.name)」及其存档和日志？") {
                        perform { _ = try Library.request(["op":"delete","instance":instance.id],as:Bool.self); return {} }
                    }
                }
            }
        } else { Button("前往游戏库创建实例") { page = .games } }
    }
    @ViewBuilder var gamesPage: some View {
        SteamSection(games: catalog.games)
        Section("本机游戏") {
            Button("导入 Steam 游戏文件") { select("import_game") }
            if !catalog.games.isEmpty {
                Picker("游戏版本",selection:$gameID) { ForEach(catalog.games) { Text("\($0.version) · \($0.id.prefix(8))").tag($0.id) } }
                TextField("实例名称",text:$name)
                Button("创建实例") { create() }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }
        Section("本机存储") {
            Button("清理未使用的 Mod 文件") {
                confirm("清理无实例引用的 Mod 包和已停用的运行目录？这些旧目录内的 Mod 配置也会删除。") {
                    perform {
                        let count=try Library.request(["op":"clean_cache"],as:Int.self)
                        return {cacheStatus="已清理 "+String(count)+" 个目录"}
                    }
                }
            }
            if !cacheStatus.isEmpty { Text(cacheStatus).font(.caption) }
        }
    }
    @ViewBuilder var packsPage: some View {
        Section {
            selector
            TextField("整合包名称",text:$packName)
            if let instance { Button("保存当前 Mod 组合") {
                let title=packName.isEmpty ? instance.name : packName
                perform { try Exchange.export(instance,to:Exchange.packs,name:title); return {} }
            } }
            Button("导入整合包") { select("store_pack") }
        }
        ForEach(packs,id:\.self) { pack in
            Section(pack.deletingPathExtension().lastPathComponent) {
                Button("创建独立实例") { perform { let result=try Exchange.restore(pack); return {instanceID=result.id;page = .instances} } }
                if let instance { Button("应用到当前实例") {
                    confirm("用这个整合包替换「\(instance.name)」的 Mod 组合？") { perform { _ = try Exchange.restore(pack,into:instance.id); return {} } }
                } }
                ShareLink("导出整合包",item:pack)
                Button("删除整合包",role:.destructive) { confirm("删除此整合包？") { perform {try FileManager.default.removeItem(at:pack);return {}} } }
            }
        }
    }
}
