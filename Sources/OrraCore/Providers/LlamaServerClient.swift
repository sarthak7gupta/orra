import Foundation
import os

/// One authenticated loopback worker. The signed executable is verified on every launch.
public actor LlamaServerClient {
    public static let shared = LlamaServerClient()

    private var process: Process?
    private var port = 0
    private var apiKey = ""
    private var loadedModelPath: String?
    private var installation: [Date]?
    private var ready = false
    private var idleTask: Task<Void, Never>?
    private static let contextSize = 4096

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.urlCache = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    private static let activeProcess = OSAllocatedUnfairLock<Process?>(initialState: nil)

    public static func shutdownSync() {
        let proc = activeProcess.withLock { p -> Process? in
            defer { p = nil }
            return p
        }
        if let proc, proc.isRunning { proc.terminate() }
    }

    public func shutdown() {
        idleTask?.cancel()
        if let process, process.isRunning { process.terminate() }
        process = nil
        loadedModelPath = nil
        ready = false
        port = 0
        apiKey = ""
        Self.activeProcess.withLock { $0 = nil }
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

    func complete(_ input: BaseCompletion, manager: LocalModelManager, modelPath: String) async throws -> String? {
        try Task.checkCancellation()
        guard let worker = try await ensureRunning(manager: manager, modelPath: modelPath) else { return nil }
        let budget = Self.contextSize - input.maxTokens - 8
        let req: URLRequest
        if input.prompt.utf8.count <= budget {
            req = try request("completion", body: Body(prompt: input.prompt, n_predict: input.maxTokens, grammar: input.grammar))
        } else {
            // Only long drafts need a tokenizer round trip. Keep the real tail even for multi-byte scripts.
            struct TokenInput: Encodable {
                let content: String
                let add_special = false
                let parse_special = false
            }
            struct Tokens: Decodable { let tokens: [Int] }
            let tokenize = try request("tokenize", body: TokenInput(content: input.prompt))
            let (data, response) = try await session.data(for: tokenize)
            guard process === worker, (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw OrraError.localRuntimeMissing("Local tokenization failed.")
            }
            let tokens = try JSONDecoder().decode(Tokens.self, from: data).tokens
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

    private func ensureRunning(manager: LocalModelManager, modelPath: String) async throws -> Process? {
        let dates = manager.installationDates(.qwen35Base)
        if process?.isRunning != true || loadedModelPath != modelPath || dates != installation {
            shutdown()
            guard let executable = manager.verifiedEngine(named: "llama-server") else { return nil }
            let proc = Process()
            port = Int.random(in: 49200...59900)
            apiKey = UUID().uuidString
            proc.executableURL = executable
            proc.arguments = [
                "-m", modelPath, "--host", "127.0.0.1", "--port", String(port),
                "--api-key", apiKey, "--no-webui", "-c", String(Self.contextSize),
                "-ngl", "99", "-np", "1", "--cache-ram", "256"
            ]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            process = proc
            loadedModelPath = modelPath
            installation = dates
            Self.activeProcess.withLock { $0 = proc }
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
        let deadline = Date().addingTimeInterval(15)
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
