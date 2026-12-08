import SwiftUI
import UniformTypeIdentifiers

struct Launcher: View {
    let start: (Launch) throws -> Void
    @State private var catalog = Catalog()
    @State private var instanceID = ""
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
        case instances = "实例", games = "游戏库", mods = "模组", packs = "整合包", cloud = "同步"
        var id: Self { self }
        var icon: String {
            switch self {
            case .instances: return "play.rectangle"
            case .games: return "books.vertical"
            case .mods: return "puzzlepiece.extension"
            case .packs: return "shippingbox"
            case .cloud: return "icloud"
            }
        }
    }
    @State private var page: Page = .instances
    @State private var listings: [ModListing] = []
    @State private var versions: [GameListing] = []
    @State private var query = ""
    @State private var gameQuery = ""
    @State private var packs: [URL] = []
    @State private var snapshots: [Exchange.Snapshot] = []
    @State private var folderName = ""
    @State private var packName = ""
    @State private var rename = ""
    @State private var showConfirmation = false
    @State private var actionTitle = ""
    @State private var confirmedAction: (() -> Void)?
    @State private var cacheStatus = ""
    @State private var browsing = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            #if os(macOS)
            NavigationSplitView {
                List(Page.allCases, selection: $page) { item in
                    Label(item.rawValue, systemImage:item.icon).tag(item)
                }.navigationTitle("Custos")
            } detail: { content(page) }
            #else
            TabView(selection:$page) {
                ForEach(Page.allCases) { item in
                    NavigationStack { content(item) }
                        .tabItem { Label(item.rawValue,systemImage:item.icon) }.tag(item)
                }
            }
            #endif
        }
        .disabled(working)
        .overlay { if working { ProgressView().padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)) } }
        .confirmationDialog(actionTitle,isPresented:$showConfirmation,titleVisibility:.visible) {
            Button("确认",role:.destructive) { let action=confirmedAction; confirmedAction=nil; action?() }
        }
        .onChange(of: page) { _, current in if current == .cloud { refreshCloud() } }
        .onChange(of: phase) { _, state in if state == .active && page == .cloud { refreshCloud() } }
            .task { do { try reload() } catch { self.error = error.localizedDescription } }
            .alert("操作失败", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) { Button("好") {} } message: { Text(error) }
            .sheet(isPresented: $showLog) {
                VStack(alignment: .leading) {
                    HStack { Text("运行日志").font(.headline); Spacer(); Button("完成") { showLog = false } }
                    ScrollView { Text(log.isEmpty ? "还没有运行记录" : log).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                }.padding()
            }
            .fileImporter(isPresented: $picker, allowedContentTypes: folder ? [.folder] : [.data]) { result in
                guard case let .success(url) = result else { return }
                let op = operation
                let id = instanceID
                perform {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    switch op {
                    case "sync_folder":
                        try Exchange.remember(url)
                        let result=try Exchange.withFolder { ($0.lastPathComponent, try Exchange.snapshots(in:$0)) }
                        return { folderName=result.0; snapshots=result.1 }
                    case "import_bundle":
                        let result = try Exchange.restore(url)
                        return { instanceID=result.id; page = .instances }
                    case "store_pack":
                        let dir = Exchange.packs
                        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
                        try Library.validatePack(url)
                        let file=dir.appendingPathComponent(UUID().uuidString + " " + url.deletingPathExtension().lastPathComponent + ".custospack")
                        try FileManager.default.copyItem(at:url,to:file)
                        return {}
                    default: break
                    }
                    if op == "import_game" {
                        let game = try Library.request(["op":op, "path":url.path], as: Game.self)
                        return { gameID = game.id }
                    }
                    _ = try Library.request(["op":op,"instance":id,"path":url.path], as: Instance.self)
                    return {}
                }
            }
    }
    private func select(_ op: String, folder: Bool = false) { operation = op; self.folder = folder; picker = true }
    private func reload() throws {
        try FileManager.default.createDirectory(at:Exchange.packs,withIntermediateDirectories:true)
        packs = try Exchange.list(Exchange.packs,ext:"custospack")
        catalog = try Library.request(["op":"list"], as: Catalog.self)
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
        mutate(command)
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

    func content(_ item: Page) -> some View {
        Form {
            switch item {
            case .instances: instancesPage
            case .games: gamesPage
            case .mods: modsPage
            case .packs: packsPage
            case .cloud: cloudPage
            }
        }.formStyle(.grouped).navigationTitle(item.rawValue)
    }

    @ViewBuilder var instancesPage: some View {
        if let instance {
            Section {
                selector
                LabeledContent("游戏版本",value:catalog.games.first(where:{$0.id==instance.game})?.version ?? instance.game)
                Button("启动游戏",systemImage:"play.fill") { launch() }.accessibilityIdentifier("launchGame")
                Button("查看运行日志") { logs() }
                Button("导入存档文件夹") { select("import_slot",folder:true) }
            }
            #if os(iOS)
            Section("操作与触感") {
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
        Section("在线游戏库") {
            Button("检索 GitHub 版本") { network { versions = try await Transfers.games() } }
            if !versions.isEmpty { TextField("搜索名称或版本",text:$gameQuery) }
            ForEach(versions.filter { gameQuery.isEmpty || ($0.name+$0.version).localizedCaseInsensitiveContains(gameQuery) }) { entry in
                Button("下载 \(entry.name) · \(entry.version)") { network {
                    let game = try await Transfers.importGame(entry)
                    gameID=game.id; try reload()
                } }.disabled(catalog.games.contains(where:{$0.id == entry.id}))
            }
        }
    }
    @ViewBuilder var modsPage: some View {
        Section { selector
            Picker("浏览范围",selection:$browsing) { Text("已安装").tag(false); Text("在线浏览").tag(true) }.pickerStyle(.segmented)
        }
        if browsing {
            Section("Balatro Mod Index") {
                Button(listings.isEmpty ? "载入 Mod 目录" : "刷新目录（\(listings.count)）") { network { listings=try await Transfers.mods() } }
                TextField("搜索 Mod 或作者",text:$query)
                ForEach(listings.filter { query.isEmpty || ($0.name+($0.owner ?? "")+$0.pathname).localizedCaseInsensitiveContains(query) }) { entry in
                    VStack(alignment:.leading) {
                        Text(entry.name).font(.headline)
                        Text([entry.owner,entry.version].compactMap{$0}.joined(separator:" · ")).font(.caption)
                        if let summary=entry.description { Text(summary).lineLimit(2).font(.caption) }
                        if let instance, let link=entry.download_url.flatMap(URL.init(string:)), link.scheme=="https" {
                            Button("安装到「\(instance.name)」") { network {
                                let archive=try await Transfers.download(link)
                                defer { try? FileManager.default.removeItem(at:archive) }
                                _ = try await Task.detached { try Library.request(["op":"install","instance":instance.id,"path":archive.path],as:Instance.self) }.value
                                browsing=false; try reload()
                            } }
                        }
                    }
                }
            }
        } else if let instance {
            Section {
                Button("导入 ZIP") { select("install") }; Button("导入文件夹") { select("install",folder:true) }
            }
            ForEach(instance.mods.values.sorted{$0.package.id<$1.package.id},id:\.package.id) { item in
                Section {
                    Toggle(isOn:Binding(get:{item.enabled},set:{mutate(["op":"toggle","instance":instance.id,"mod":item.package.id,"enabled":$0])})) {
                        Text(item.package.name); Text("\(item.package.version) · \(item.package.digest.prefix(8))").font(.caption)
                    }
                    Button("移除此 Mod",role:.destructive) {
                        confirm("从「\(instance.name)」移除 \(item.package.name)？") {
                            mutate(["op":"remove_mod","instance":instance.id,"mod":item.package.id])
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder var packsPage: some View {
        Section {
            selector
            TextField("整合包名称",text:$packName)
            if let instance { Button("保存当前 Mod 组合") {
                let title=packName.isEmpty ? instance.name : packName
                perform { try Exchange.export(instance,kind:"pack",to:Exchange.packs,name:title); return {} }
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
    @ViewBuilder var cloudPage: some View {
        Section("iCloud 云盘") {
            Button(folderName.isEmpty ? "选择共用文件夹" : "更换文件夹 · "+folderName) { select("sync_folder",folder:true) }
            if !folderName.isEmpty {
                Button("断开文件夹") {
                    UserDefaults.standard.removeObject(forKey:Exchange.bookmark)
                    folderName=""; snapshots=[]
                }
            }
            Text("两台设备选择同一个 iCloud 云盘文件夹。上传包含 Mod 与存档的快照，接收时恢复为独立实例。").font(.caption)
            selector
            if let instance { Button("上传当前快照") {
                perform {
                    let files = try Exchange.withFolder { folder in
                        try Exchange.export(instance,kind:"snapshot",to:folder,name:instance.name)
                        return try Exchange.snapshots(in:folder)
                    }
                    return { snapshots=files }
                }
            }.disabled(folderName.isEmpty) }
            Button("刷新快照") { refreshCloud() }.disabled(folderName.isEmpty)
        }
        Section("可恢复的快照") {
            ForEach(snapshots) { item in
                Button {
                    perform {
                        let result=try Exchange.withFolder { try Exchange.restore($0.appendingPathComponent(item.url.lastPathComponent)) }
                        return { instanceID=result.id; page = .instances }
                    }
                } label: {
                    VStack(alignment:.leading) {
                        Text(item.url.deletingPathExtension().lastPathComponent)
                        Text(item.status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Button("从文件恢复快照") { select("import_bundle") }
        }
    }
    func refreshCloud() {
        guard UserDefaults.standard.data(forKey:Exchange.bookmark) != nil else { return }
        perform {
            let result=try Exchange.withFolder { folder in (folder.lastPathComponent,try Exchange.snapshots(in:folder)) }
            return { folderName=result.0; snapshots=result.1 }
        }
    }
    func network(_ work: @escaping @MainActor () async throws -> Void) {
        working=true
        Task { @MainActor in
            defer {working=false}
            do {try await work()} catch { self.error=error.localizedDescription }
        }
    }
}
