import ServiceManagement
import SwiftUI

@MainActor
final class Settings: ObservableObject {
    struct Agent: Identifiable, Equatable { var id, name, command: String }
    struct Model: Hashable { let id, name: String }
    static let roles = [("review", "复习评判", "要快"), ("ask", "提问讲解", "要快，截图需要支持图片"), ("write", "起草和修改", "可以慢一点，写得更好")]

    @Published var vault = ""
    @Published var vaults: [String] = []
    @Published var agents: [Agent] = []
    @Published var use: [String: (agent: String, model: String)] = [:]
    @Published var models: [String: [Model]] = [:]
    @Published var status: [String: String] = [:]
    @Published var error: String?
    @Published var saved = false
    @Published var page = Capture.pageOn { didSet { UserDefaults.standard.set(page, forKey: Capture.pageKey) } }
    @Published var login = SMAppService.mainApp.status == .enabled
    let core: Core
    init(_ core: Core) { self.core = core }

    private var json: JSON {
        ["agents": agents.map { ["id": $0.id, "name": $0.name, "command": $0.command.split(separator: " ").map(String.init)] as JSON },
         "use": use.mapValues { $0.model.isEmpty ? ["agent": $0.agent] : ["agent": $0.agent, "model": $0.model] }]
    }

    func load() async {
        do {
            let r = try await core.call("settings")
            vault = r["vault"] as? String ?? ""
            vaults = r["vaults"] as? [String] ?? []
            agents = (r["agents"] as? [JSON] ?? []).map {
                Agent(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "", command: ($0["command"] as? [String] ?? []).joined(separator: " "))
            }
            use = (r["use"] as? [String: JSON] ?? [:]).mapValues { ($0["agent"] as? String ?? "", $0["model"] as? String ?? "") }
            for id in Set(use.values.map(\.agent)) where models[id] == nil { test(id) }
        } catch { self.error = error.localizedDescription }
    }

    /// 启动一次，确认能用并取回模型列表。
    func test(_ id: String) {
        status[id] = "连接中…"
        Task {
            do {
                let r = try await core.call("try_agent", ["agent": id, "settings": json])
                models[id] = (r["models"] as? [JSON] ?? []).map { Model(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "") }
                status[id] = "可以连接" + (r["images"] as? Bool == true ? "，支持图片" : "，不支持图片")
            } catch { status[id] = error.localizedDescription }
        }
    }

    func save() {
        Task {
            do { _ = try await core.call("save_settings", ["settings": json]); (error, saved) = (nil, true) }
            catch { self.error = error.localizedDescription }
        }
    }
    func setLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { self.error = error.localizedDescription }
        login = SMAppService.mainApp.status == .enabled
    }
    func add() { agents.append(Agent(id: "a" + UUID().uuidString.prefix(8).lowercased(), name: "新的 agent", command: "")); saved = false }
}

struct SettingsView: View {
    @ObservedObject var settings: Settings
    let switchVault: (String) -> Void
    let chooseVault: () -> Void

    var body: some View {
        Form {
            Section("知识库") {
                HStack {
                    if settings.vaults.isEmpty { Text("还没有选择"); Spacer() } else {
                        Picker("当前知识库", selection: Binding(get: { settings.vault }, set: switchVault)) {
                            ForEach(settings.vaults, id: \.self) { Text(($0 as NSString).lastPathComponent).tag($0) }
                        }
                    }
                    Button("添加…", action: chooseVault).help("选一个已有的，或新建一个空文件夹从头开始")
                }
                if !settings.vault.isEmpty { Text(settings.vault).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                Toggle("开机时启动", isOn: Binding(get: { settings.login }, set: settings.setLogin))
            }
            HotKeysSection()
            Section {
                Toggle("选词提问时带上前后的内容", isOn: $settings.page)
            } header: { Text("提问") } footer: { Text("只取选中位置前后各约 2000 字，会发给负责提问的 agent，沉淀时也会发给负责起草的 agent。每次提问都能看到带了什么，也可以去掉。").font(.caption).foregroundStyle(.secondary) }
            Section("每类任务用哪个 agent") {
                ForEach(Settings.roles, id: \.0) { role, name, hint in
                    let now = settings.use[role] ?? ("", "")
                    let list = settings.models[now.agent] ?? []
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(name)
                            Text(hint).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Picker("", selection: Binding(get: { now.agent }, set: { set(role, $0, "") })) { ForEach(settings.agents) { Text($0.name).tag($0.id) } }.labelsHidden().fixedSize()
                            Picker("", selection: Binding(get: { now.model }, set: { set(role, now.agent, $0) })) {
                                Text("默认模型").tag("")
                                if !now.model.isEmpty && !list.contains(where: { $0.id == now.model }) { Text(now.model).tag(now.model) }
                                ForEach(list, id: \.id) { Text($0.name).tag($0.id) }
                            }
                            .labelsHidden().frame(width: 190)
                        }
                    }
                }
            }
            Section {
                ForEach($settings.agents) { $a in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("", text: $a.name, prompt: Text("名称")).labelsHidden().frame(width: 110)
                            TextField("", text: $a.command, prompt: Text("启动命令，例如 agy acp")).labelsHidden().font(.system(.callout, design: .monospaced))
                            Button("试连") { settings.test(a.id) }.disabled(a.command.isEmpty)
                            Button { let id = a.id; settings.agents.removeAll { $0.id == id }; settings.saved = false } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).disabled(settings.use.values.contains { $0.agent == a.id })
                        }
                        if let s = settings.status[a.id] { Text(s).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                }
                Button("添加 agent", action: settings.add)
            } header: { Text("Agent") } footer: { Text("任何支持 ACP 的 agent 都可以，填它的启动命令。登录和额度沿用各 agent 自己的。").font(.caption).foregroundStyle(.secondary) }
            HStack {
                if let e = settings.error { Text(e).foregroundStyle(.red) } else if settings.saved { Text("已保存").foregroundStyle(.secondary) }
                Spacer()
                Button("保存", action: settings.save).buttonStyle(.borderedProminent)
            }
        }
        .formStyle(.grouped)
        .frame(width: 640, height: 690)
        .task { await settings.load() }
    }

    private func set(_ role: String, _ agent: String, _ model: String) {
        settings.use[role] = (agent, model)
        settings.saved = false
        if settings.models[agent] == nil { settings.test(agent) }
    }
}
