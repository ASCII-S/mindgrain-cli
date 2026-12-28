import Foundation

struct CoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
typealias JSON = [String: Any]

/// 与 `mindgrain serve` 通信。规则都在那边，这里只收发 JSON。
@MainActor
final class Core {
    var onEvent: (JSON) -> Void = { _ in }
    private var process: Process?
    private var input: FileHandle?
    private var waiting: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var lastID = 0

    func call(_ method: String, _ params: JSON = [:]) async throws -> JSON {
        if process == nil { try start() }
        lastID += 1
        let id = lastID
        return try await withCheckedThrowingContinuation { c in
            waiting[id] = c
            send(["id": id, "method": method, "params": params])
        }
    }

    /// 让正在说话的 agent 停下。
    func stop() { if process != nil { send(["method": "stop"]) } }

    func quit() { process?.terminate() }

    private func send(_ message: JSON) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? input?.write(contentsOf: data + Data("\n".utf8))
    }

    private func start() throws {
        guard let cli = Bundle.main.object(forInfoDictionaryKey: "MindgrainCLI") as? String,
              FileManager.default.fileExists(atPath: cli) else {
            throw CoreError(message: "找不到 mindgrain 核心，请重新运行 app/build.sh")
        }
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["node", cli, "serve"]
        // 从 Finder 或开机启动时没有终端里的 PATH
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        env["PATH"] = ["\(home)/.local/bin", "\(home)/.npm-global/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        p.environment = env
        p.standardInput = stdin
        p.standardOutput = stdout
        p.terminationHandler = { [weak self] ended in
            Task { @MainActor in self?.ended(ended) }
        }
        try p.run()
        process = p
        input = stdin.fileHandleForWriting
        Task { [weak self] in
            do { for try await line in stdout.fileHandleForReading.bytes.lines { self?.receive(line) } } catch {}
        }
    }

    private func ended(_ p: Process) {
        guard p === process else { return }
        process = nil
        input = nil
        let all = waiting.values
        waiting = [:]
        for c in all { c.resume(throwing: CoreError(message: "mindgrain 核心意外退出（\(p.terminationStatus)）")) }
    }

    private func receive(_ line: String) {
        guard let m = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSON else { return }
        if m["event"] != nil { return onEvent(m) }
        guard let id = m["id"] as? Int, let c = waiting.removeValue(forKey: id) else { return }
        if let e = m["error"] as? String { c.resume(throwing: CoreError(message: e)) }
        else { c.resume(returning: m["result"] as? JSON ?? [:]) }
    }
}
