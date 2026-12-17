import Foundation
import os

/// Manages a warm, localhost-only `llama-server` process for ultra-low-latency (~60–150 ms)
/// inline Tab autocomplete with KV-cache prompt reuse and GBNF prefix-grammar BPE healing.
public actor LlamaServerClient {
    public static let shared = LlamaServerClient()

    private var process: Process?
    private var port: Int = 0
    private var apiKey: String = ""
    private var loadedModelPath: String?
    private var lastUsedAt: Date = .distantPast
    private var idleTask: Task<Void, Never>?

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    /// Keeps a reference for synchronous termination on app exit.
    private static let activeProcess = OSAllocatedUnfairLock<Process?>(initialState: nil)

    public static func shutdownSync() {
        let proc = activeProcess.withLock { p -> Process? in
            let current = p
            p = nil
            return current
        }
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    public func shutdown() {
        idleTask?.cancel()
        idleTask = nil
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        loadedModelPath = nil
        port = 0
        Self.activeProcess.withLock { $0 = nil }
    }

    public func complete(
        serverExecutable: URL,
        modelPath: String,
        prompt: String,
        grammar: String?,
        maxTokens: Int,
        stop: [String]
    ) async throws -> String {
        try await ensureRunning(serverExecutable: serverExecutable, modelPath: modelPath)
        lastUsedAt = Date()
        scheduleIdleShutdown()

        guard let url = URL(string: "http://127.0.0.1:\(port)/completion") else {
            throw OrraError.localRuntimeMissing("Invalid local autocomplete server URL.")
        }

        struct RequestBody: Encodable {
            let prompt: String
            let n_predict: Int
            let temperature: Double
            let repeat_penalty: Double
            let cache_prompt: Bool
            let stop: [String]
            let grammar: String?
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(
            RequestBody(
                prompt: prompt,
                n_predict: maxTokens,
                temperature: 0.0,
                repeat_penalty: 1.1,
                cache_prompt: true,
                stop: stop,
                grammar: grammar
            )
        )

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw OrraError.localRuntimeMissing("Local autocomplete server returned an error.")
        }

        struct ResponseBody: Decodable {
            let content: String
        }
        let decoded = try JSONDecoder().decode(ResponseBody.self, from: data)
        return decoded.content
    }

    private func ensureRunning(serverExecutable: URL, modelPath: String) async throws {
        if let proc = process, proc.isRunning, loadedModelPath == modelPath, port > 0 {
            return
        }
        shutdown()

        let chosenPort = Int.random(in: 49200...59900)
        let key = UUID().uuidString

        let proc = Process()
        proc.executableURL = serverExecutable
        proc.arguments = [
            "-m", modelPath,
            "--host", "127.0.0.1",
            "--port", String(chosenPort),
            "--api-key", key,
            "--no-webui",
            "-c", "2048",
            "-ngl", "99",
            "-np", "1",
            "--cache-ram", "256"
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        try proc.run()
        self.process = proc
        self.port = chosenPort
        self.apiKey = key
        self.loadedModelPath = modelPath
        Self.activeProcess.withLock { $0 = proc }

        // Poll /health on localhost until the model finishes loading into Metal (~1s).
        let healthURL = URL(string: "http://127.0.0.1:\(chosenPort)/health")!
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            try Task.checkCancellation()
            guard proc.isRunning else {
                shutdown()
                throw OrraError.localRuntimeMissing("Local autocomplete server exited unexpectedly.")
            }
            var req = URLRequest(url: healthURL)
            req.timeoutInterval = 1
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200 {
                return
            }
            try await Task.sleep(for: .milliseconds(60))
        }

        shutdown()
        throw OrraError.localRuntimeMissing("Local autocomplete server timed out while loading.")
    }

    private func scheduleIdleShutdown() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(600))
            guard let self, !Task.isCancelled else { return }
            await self.shutdownIfIdle()
        }
    }

    private func shutdownIfIdle() {
        if Date().timeIntervalSince(lastUsedAt) >= 590 {
            shutdown()
        }
    }
}
