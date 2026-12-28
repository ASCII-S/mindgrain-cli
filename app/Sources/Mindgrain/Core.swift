import Foundation

struct CoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
typealias JSON = [String: Any]

/// 与 `mindgrain serve` 通信。规则都在那边，这里只收发 JSON。
@MainActor
final class Core {
    private struct Waiting { let done: CheckedContinuation<JSON, Error>; let event: (JSON) -> Void }
    private var process: Process?
    private var input: FileHandle?
    private var waiting: [Int: Waiting] = [:]
    private var lastID = 0

    func call(_ method: String, _ params: JSON = [:], onEvent: @escaping (JSON) -> Void = { _ in }) async throws -> JSON {
        if process == nil { try start() }
        lastID += 1
        let id = lastID
        return try await withCheckedThrowingContinuation { c in
            waiting[id] = Waiting(done: c, event: onEvent)
            send(["id": id, "method": method, "params": params])
        }
    }

    /// 让正在说话的 agent 停下。
    func stop(_ role: String) { if process != nil { send(["method": "stop", "params": ["role": role]]) } }

    func quit() { process?.terminate() }

    private func send(_ message: JSON) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? input?.write(contentsOf: data + Data("\n".utf8))
    }

    private func start() throws {
        // 核心和 Node 都在软件包里，不依赖源码目录
        guard let res = Bundle.main.resourceURL, FileManager.default.fileExists(atPath: res.appending(path: "core/src/cli.ts").path) else {
            throw CoreError(message: "软件包不完整，请重新安装")
        }
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = res.appending(path: "node")
        p.arguments = [res.appending(path: "core/src/cli.ts").path, "serve"]
        // 从程序坞或开机启动时没有终端里的 PATH，这里补上常见的安装位置，供启动 agent 用
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        env["PATH"] = ["\(home)/.local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"].joined(separator: ":")
        p.environment = env
        p.standardInput = stdin
        p.standardOutput = stdout
        p.terminationHandler = { [weak self] ended in Task { @MainActor in self?.ended(ended) } }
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
        for w in all { w.done.resume(throwing: CoreError(message: "核心意外退出（\(p.terminationStatus)），请再试一次")) }
    }

    private func receive(_ line: String) {
        guard let m = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSON, let id = m["id"] as? Int else { return }
        if m["event"] != nil { waiting[id]?.event(m); return }
        guard let w = waiting.removeValue(forKey: id) else { return }
        if let e = m["error"] as? String { w.done.resume(throwing: CoreError(message: e)) }
        else { w.done.resume(returning: m["result"] as? JSON ?? [:]) }
    }
}
