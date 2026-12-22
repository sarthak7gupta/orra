import Foundation
import os

extension LocalModelManager {
    /// If Orra crashes, its server keeps the model in memory with nobody to stop it.
    /// Only stops a process running our own helper whose parent has already exited.
    public func terminateOrphanedServer() {
        guard let helper = realpath(engineURL(named: "llama-server").path, nil) else { return }
        defer { free(helper) }
        // Leave room for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        for pid in pids.prefix(max(0, count)) {
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            var info = proc_bsdinfo()
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0, strcmp(path, helper) == 0,
                  proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0,
                  info.pbi_ppid == 1 else { continue }
            kill(pid, SIGTERM)
        }
    }
}

/// Edits text with the on-device Qwen that already serves Tab suggestions.
struct LocalEditor: LLMProvider {
    let manager: LocalModelManager

    func complete(prompt: PromptPair) async throws -> String {
        try await LlamaServerClient.shared.reply(to: prompt, manager: manager, model: .qwen35Base)
    }
}

/// One authenticated loopback worker. The signed executable is verified on every launch.
public actor LlamaServerClient {
    public static let shared = LlamaServerClient(contextSize: 4096)
    /// Custom files get their own worker, so using one for cleanup doesn't unload the autocomplete model.
    /// shortcut: different custom files for cleanup and autocomplete take turns, use one worker per file if that is common
    public static let custom = LlamaServerClient(contextSize: 8192)

    static func serving(_ model: ManagedModel) -> LlamaServerClient { model.isCustom ? custom : shared }

    private init(contextSize: Int) { self.contextSize = contextSize }

    private var process: Process?
    private var port = 0
    private var apiKey = ""
    private var loadedModelPath: String?
    private var installation: [Date]?
    private var ready = false
    private var idleTask: Task<Void, Never>?
    private let contextSize: Int

    private let session = LlamaServerClient.makeSession(timeout: 15)
    private let replySession = LlamaServerClient.makeSession(timeout: 90)

    private static func makeSession(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = timeout
        config.urlCache = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }

    private static let activeProcesses = OSAllocatedUnfairLock<[Process]>(initialState: [])

    public static func shutdownSync() {
        let running = activeProcesses.withLock { list in
            defer { list = [] }
            return list
        }
        for proc in running where proc.isRunning { proc.terminate() }
    }

    public func shutdown() {
        idleTask?.cancel()
        if let process {
            if process.isRunning { process.terminate() }
            Self.activeProcesses.withLock { $0.removeAll { $0 === process } }
        }
        process = nil
        loadedModelPath = nil
        ready = false
        port = 0
        apiKey = ""
    }

    private func request(_ path: String, body: some Encodable) throws -> URLRequest {
        guard process?.isRunning == true, ready,
              let url = URL(string: "http://127.0.0.1:\(port)/\(path)") else {
            throw OrraError.localRuntimeMissing("Local autocomplete server unavailable.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONEncoder().encode(body)
        return req
    }

    private struct Body<P: Encodable>: Encodable {
        let prompt: P
        let n_predict: Int
        let grammar: String
        let temperature = 0.0
        // A penalty on the prompt makes repeating a name, date or version less likely.
        let repeat_penalty = 1.0
        let cache_prompt = true
        let stream = true
        let stop = BaseCompletion.stop
    }

    func complete(_ input: BaseCompletion, manager: LocalModelManager, model: ManagedModel) async throws -> String? {
        try Task.checkCancellation()
        guard let worker = try await ensureRunning(manager: manager, model: model) else { return nil }
        let budget = contextSize - input.maxTokens - 8
        let req: URLRequest
        if input.prompt.utf8.count <= budget {
            req = try request("completion", body: Body(prompt: input.prompt, n_predict: input.maxTokens, grammar: input.grammar))
        } else {
            // Only long drafts need a tokenizer round trip. Keep the real tail even for multi-byte scripts.
            let tokens = try await tokenize(input.prompt, worker: worker)
            req = try request("completion", body: Body(prompt: tokens.suffix(budget), n_predict: input.maxTokens, grammar: input.grammar))
        }
        try Task.checkCancellation()
        struct Chunk: Decodable {
            let content: String
            let stop: Bool
            let stop_type: String?
        }
        let (bytes, response) = try await session.bytes(for: req)
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw OrraError.localRuntimeMissing("Local autocomplete server returned an error.")
        }
        var output = ""
        let decoder = JSONDecoder()
        for try await line in bytes.lines where line.hasPrefix("data:") {
            try Task.checkCancellation()
            guard process === worker else { throw CancellationError() }
            let chunk = try decoder.decode(Chunk.self, from: Data(line.dropFirst(5).utf8))
            output += chunk.content
            if chunk.stop || input.finished(output) {
                return try input.continuation(output, hitLimit: chunk.stop_type == "limit")
            }
        }
        throw OrraError.decodingError("Incomplete autocomplete stream.")
    }

    private func tokenize(_ text: String, worker: Process) async throws -> [Int] {
        struct TokenInput: Encodable {
            let content: String
            let add_special = false
            let parse_special = false
        }
        struct Tokens: Decodable { let tokens: [Int] }
        let (data, response) = try await session.data(for: request("tokenize", body: TokenInput(content: text)))
        guard process === worker, (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw OrraError.localRuntimeMissing("Local tokenization failed.")
        }
        return try JSONDecoder().decode(Tokens.self, from: data).tokens
    }

    /// Answers one instruction in full, or throws. A cut-off reply would delete the end of the user's text.
    func reply(to prompt: PromptPair, manager: LocalModelManager, model: ManagedModel) async throws -> String {
        guard let worker = try await ensureRunning(manager: manager, model: model) else {
            throw OrraError.localRuntimeMissing("Reinstall Qwen 3.5 2B in Local Models.")
        }
        // Keep chat control tokens in the user's text from ending the turn.
        let hasMarkers = prompt.user.contains("<|")
        let user = prompt.user.replacingOccurrences(of: "<|", with: "< |")
        func turn(_ user: String) -> String {
            "<|im_start|>user\n\(user)<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
        }
        let text = "<|im_start|>system\n\(prompt.system)<|im_end|>\n"
            + prompt.examples.map { turn($0.user) + $0.reply + "<|im_end|>\n" }.joined() + turn(user)
        let room = contextSize - (try await tokenize(text, worker: worker).count) - 8
        // An edit can come out about as long as the text it replaces.
        let needed = try await tokenize(user, worker: worker).count
        guard room >= needed else { throw OrraError.selectionTooLong }

        struct Body: Encodable {
            let prompt: String
            let n_predict: Int
            let temperature = 0.0
            let stop = ["<|im_end|>", "<|endoftext|>"]
        }
        struct Reply: Decodable { let content: String; let stop_type: String }
        var req = try request("completion", body: Body(prompt: text, n_predict: room))
        req.timeoutInterval = 90
        let (data, response) = try await replySession.data(for: req)
        guard process === worker, (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw OrraError.localRuntimeMissing("Local model returned an error.")
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.stop_type != "limit" else { throw OrraError.incompleteResponse }
        let edited = reply.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.isEmpty else { throw OrraError.decodingError("The local model returned no text.") }
        return hasMarkers ? edited.replacingOccurrences(of: "< |", with: "<|") : edited
    }

    /// One instruction through the model's own chat template, with thinking off. All or nothing, like `reply`.
    func chat(_ prompt: PromptPair, manager: LocalModelManager, model: ManagedModel) async throws -> String {
        guard let worker = try await ensureRunning(manager: manager, model: model) else {
            throw OrraError.localRuntimeMissing("Install the engine for \(model.title) in Local Models.")
        }
        struct Message: Codable { let role: String; let content: String? }
        struct Body: Encodable {
            let messages: [Message]
            let max_tokens: Int?
            let temperature = 0.1
            let reasoning_format = "auto"
            let chat_template_kwargs = ["enable_thinking": false]
        }
        struct Reply: Decodable {
            struct Choice: Decodable { let message: Message; let finish_reason: String }
            let choices: [Choice]
        }
        let hasMarkers = prompt.user.contains("<|")
        let turns = prompt.examples.flatMap { [Message(role: "user", content: $0.user), Message(role: "assistant", content: $0.reply)] }
        let messages = [Message(role: "system", content: prompt.system)] + turns
            + [Message(role: "user", content: prompt.user.replacingOccurrences(of: "<|", with: "< |"))]
        var req = try request("v1/chat/completions", body: Body(messages: messages, max_tokens: prompt.maxTokens))
        req.timeoutInterval = 90
        let (data, response) = try await replySession.data(for: req)
        guard process === worker, let status = (response as? HTTPURLResponse)?.statusCode else { throw CancellationError() }
        guard status == 200, let choice = try JSONDecoder().decode(Reply.self, from: data).choices.first else {
            throw OrraError.localRuntimeMissing("\(model.title) couldn’t answer. The text may be too long for it.")
        }
        guard choice.finish_reason != "length" else { throw OrraError.incompleteResponse }
        let text = (choice.message.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OrraError.decodingError("The local model returned no text.") }
        return hasMarkers ? text.replacingOccurrences(of: "< |", with: "<|") : text
    }

    private func ensureRunning(manager: LocalModelManager, model: ManagedModel) async throws -> Process? {
        let modelPath = manager.file(model.files[0], for: model).path
        let dates = manager.installationDates(model)
        if process?.isRunning != true || loadedModelPath != modelPath || dates != installation {
            shutdown()
            guard let executable = manager.verifiedEngine(named: "llama-server") else { return nil }
            let proc = Process()
            port = Int.random(in: 49200...59900)
            apiKey = UUID().uuidString
            proc.executableURL = executable
            proc.arguments = [
                "-m", modelPath, "--host", "127.0.0.1", "--port", String(port),
                "--no-webui", "-c", String(contextSize),
                "-ngl", "99", "-np", "1", "--cache-ram", "256"
            ]
            // Arguments are visible to every user in `ps`; the environment is not.
            proc.environment = ProcessInfo.processInfo.environment.merging(["LLAMA_API_KEY": apiKey]) { $1 }
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            process = proc
            loadedModelPath = modelPath
            installation = dates
            Self.activeProcesses.withLock { $0.append(proc) }
        }
        guard let worker = process else { return nil }
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(600)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.shutdown()
        }

        // A cancelled first prediction leaves a warming process. Later requests must
        // still wait for readiness, and cannot tear down a replacement process.
        guard !ready else { return worker }
        var health = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/health")!)
        health.timeoutInterval = 1
        // A large custom file can take a while to read from disk.
        let deadline = Date().addingTimeInterval(model.isCustom ? 90 : 15)
        while Date() < deadline && worker.isRunning {
            try Task.checkCancellation()
            guard process === worker else { throw CancellationError() }
            if let (_, response) = try? await session.data(for: health),
               (response as? HTTPURLResponse)?.statusCode == 200, process === worker {
                ready = true
                return worker
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        if process === worker { shutdown() }
        throw OrraError.localRuntimeMissing("Local autocomplete server failed to load.")
    }
}
