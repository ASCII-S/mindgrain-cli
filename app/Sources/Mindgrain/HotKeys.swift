import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 全局快捷键，可以在设置里改，改完立刻生效。
@MainActor
final class HotKeys: ObservableObject {
    enum Action: String, CaseIterable, Codable {
        case review, ask, shoot, add, addShot
        var name: String { switch self { case .review: "复习"; case .ask: "对选中的文字提问"; case .shoot: "框选截图提问"; case .add: "把选中的文字加入提问"; case .addShot: "框选截图加入提问" } }
    }
    struct Combo: Codable, Equatable {
        /// key 是按键上显示的字；mods 用 Carbon 的写法
        var code: UInt32, mods: UInt32, key: String
        var label: String {
            [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].filter { mods & UInt32($0.0) != 0 }.map(\.1).joined() + key
        }
        init(_ code: Int, _ mods: Int, _ key: String) { (self.code, self.mods, self.key) = (UInt32(code), UInt32(mods), key) }

        /// 普通按键要配 ⌘、⌥ 或 ⌃，不然会影响打字；F1 这类可以单独用。
        init?(_ e: NSEvent) {
            var m = 0
            for (flag, bit) in [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)] where e.modifierFlags.contains(flag) { m |= bit }
            let code = Int(e.keyCode), function = Self.functions[code]
            guard function != nil || m & (controlKey | optionKey | cmdKey) != 0 else { return nil }
            let key = function ?? Self.names[code] ?? e.characters(byApplyingModifiers: [])?.uppercased() ?? ""
            guard !key.isEmpty else { return nil }
            self.init(code, m, key)
        }
        private static let functions = [kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
                                        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"]
        private static let names = [kVK_Space: "空格", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
    }
    static let defaults: [Action: Combo] = [
        .review: Combo(kVK_ANSI_R, controlKey | optionKey, "R"), .ask: Combo(kVK_ANSI_Q, optionKey, "Q"), .shoot: Combo(kVK_ANSI_S, controlKey | optionKey, "S"),
        .add: Combo(kVK_ANSI_W, optionKey, "W"), .addShot: Combo(kVK_ANSI_W, controlKey | optionKey, "W"),
    ]
    static let shared = HotKeys()

    @Published private(set) var combos = HotKeys.defaults
    @Published private(set) var errors: [Action: String] = [:]
    /// 正在录哪一个
    @Published private(set) var recording: Action?
    var run: (Action) -> Void = { _ in }
    private var refs: [EventHotKeyRef] = []
    private var monitor: Any?
    private var installed = false

    private init() {
        for a in Action.allCases {
            if let d = UserDefaults.standard.data(forKey: "hotkey.\(a.rawValue)"), let c = try? JSONDecoder().decode(Combo.self, from: d) { combos[a] = c }
        }
    }
    func label(_ a: Action) -> String { combos[a]?.label ?? "" }

    func register() {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let n = Int(id.id)
                Task { @MainActor in if Action.allCases.indices.contains(n) { HotKeys.shared.run(Action.allCases[n]) } }
                return noErr
            }, 1, &spec, nil, nil)
        }
        unregister()
        errors = [:]
        for (n, a) in Action.allCases.enumerated() {
            guard let c = combos[a] else { continue }
            var ref: EventHotKeyRef?
            let r = RegisterEventHotKey(c.code, c.mods, EventHotKeyID(signature: OSType(0x4D47_524E), id: UInt32(n)), GetApplicationEventTarget(), 0, &ref)
            if r == noErr, let ref { refs.append(ref) } else { errors[a] = "系统不让用这个组合，请换一个" }
        }
    }
    private func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
    }

    /// 开始录：先停掉现有的，免得按到时触发。
    func record(_ a: Action) {
        stop()
        unregister()
        errors[a] = nil
        recording = a
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.take(e) }
            return nil
        }
    }
    func take(_ e: NSEvent) {
        guard let a = recording else { return }
        if Int(e.keyCode) == kVK_Escape { return stop() }
        guard let c = Combo(e) else { errors[a] = "要配上 ⌘、⌥ 或 ⌃ 一起按"; return }
        set(a, c)
    }
    func set(_ a: Action, _ c: Combo) {
        if let other = Action.allCases.first(where: { $0 != a && combos[$0]?.code == c.code && combos[$0]?.mods == c.mods }) {
            errors[a] = "\(c.label) 已经用于“\(other.name)”"
            return
        }
        combos[a] = c
        if let d = try? JSONEncoder().encode(c) { UserDefaults.standard.set(d, forKey: "hotkey.\(a.rawValue)") }
        recording == nil ? register() : stop()
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording != nil else { return }
        recording = nil
        register()
    }
    func reset() {
        stop()
        for a in Action.allCases { UserDefaults.standard.removeObject(forKey: "hotkey.\(a.rawValue)") }
        combos = Self.defaults
        register()
    }
}

struct HotKeysSection: View {
    @ObservedObject private var keys = HotKeys.shared
    var body: some View {
        Section {
            ForEach(HotKeys.Action.allCases, id: \.self) { a in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(a.name)
                        Spacer()
                        let on = keys.recording == a
                        Button { on ? keys.stop() : keys.record(a) } label: {
                            Text(on ? "按下新的快捷键…" : keys.label(a)).monospacedDigit().foregroundStyle(on ? .secondary : .primary).frame(minWidth: 110)
                        }
                        .help(on ? "按 Esc 取消" : "点一下，再按新的快捷键")
                    }
                    if let e = keys.errors[a] { Text(e).font(.caption).foregroundStyle(.orange) }
                }
            }
            if keys.combos != HotKeys.defaults { Button("恢复默认", action: keys.reset) }
        } header: { Text("快捷键") } footer: { Text("点右边的按键，再按新的组合，立刻生效。在别的软件里按了没反应，多半是和它的快捷键冲突，换一个就好。").font(.caption).foregroundStyle(.secondary) }
        .onDisappear { keys.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in keys.stop() }
    }
}
