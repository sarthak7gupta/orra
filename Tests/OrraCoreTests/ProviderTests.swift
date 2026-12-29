import CryptoKit
import Foundation
import Network
@testable import OrraCore
import Testing

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

struct InMemorySecretStore: SecretStoring {
    let secrets: [String: String]
    func save(secret: String, forKey key: String) throws {}
    func readSecret(forKey key: String) -> String? { secrets[key] }
    func deleteSecret(forKey key: String) throws {}
}

@Suite("Providers & EndpointValidator", .serialized)
struct ProviderTests {
    private func makeStubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    @Test("EndpointValidator allows HTTPS and localhost HTTP, rejects remote HTTP / file / userinfo")
    func endpointValidation() throws {
        _ = try EndpointValidator.validatedBaseURL("https://api.groq.com/openai/v1/")
        _ = try EndpointValidator.validatedBaseURL("http://localhost:11434/v1")
        _ = try EndpointValidator.validatedBaseURL("http://127.0.0.1:1234/v1")

        #expect(throws: OrraError.self) { _ = try EndpointValidator.validatedBaseURL("http://example.com/v1") }
        #expect(throws: OrraError.self) { _ = try EndpointValidator.validatedBaseURL("file:///etc/passwd") }
        #expect(throws: OrraError.self) { _ = try EndpointValidator.validatedBaseURL("localhost:11434/v1") }
        #expect(throws: OrraError.self) { _ = try EndpointValidator.validatedBaseURL("https://user:pass@api.example.com/v1") }
        #expect(throws: OrraError.self) { _ = try EndpointValidator.validatedBaseURL("   ") }
    }

    @Test("The default provider session refuses redirects", .timeLimit(.minutes(1)))
    func providerRedirects() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        defer { listener.cancel() }
        // Any request answered here succeeds unless it is the first hop.
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let first = String(decoding: data ?? Data(), as: UTF8.self).hasPrefix("POST /v1/")
                let body = #"{"choices":[{"message":{"content":"leaked"}}]}"#
                let reply = first
                    ? "HTTP/1.1 307 Temporary Redirect\r\nLocation: /elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    : "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        await withCheckedContinuation { ready in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: .global())
        }
        let base = "http://127.0.0.1:\(try #require(listener.port).rawValue)/v1"
        let prompt = PromptPair(system: "", user: "x")
        // Control: an ordinary session does follow it.
        let followed = try await OpenAICompatibleLLMProvider(baseURL: base, apiKey: "k", model: "m", session: .shared).complete(prompt: prompt)
        #expect(followed == "leaked")
        await #expect(throws: OrraError.apiError(statusCode: 307, message: safeHTTPStatusMessage(307))) {
            _ = try await OpenAICompatibleLLMProvider(baseURL: base, apiKey: "k", model: "m").complete(prompt: prompt)
        }
    }

    @Test("A reply cut off by the token limit is an error, not text")
    func cutOffReplies() async throws {
        let session = makeStubSession()
        let prompt = PromptPair(system: "", user: "x")
        func answer(_ body: String) {
            StubURLProtocol.handler = { (HTTPURLResponse(url: $0.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8)) }
        }
        answer(#"{"choices":[{"finish_reason":"length","message":{"content":"half"}}]}"#)
        await #expect(throws: OrraError.incompleteResponse) {
            _ = try await OpenAICompatibleLLMProvider(baseURL: "https://api.example.com/v1", apiKey: "k", model: "m", session: session).complete(prompt: prompt)
        }
        answer(#"{"stop_reason":"max_tokens","content":[{"type":"text","text":"half"}]}"#)
        await #expect(throws: OrraError.incompleteResponse) {
            _ = try await AnthropicLLMProvider(apiKey: "k", model: "m", session: session).complete(prompt: prompt)
        }
        answer(#"{"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"text":"half"}]}}]}"#)
        await #expect(throws: OrraError.incompleteResponse) {
            _ = try await GeminiLLMProvider(apiKey: "k", model: "gemini-2.5-flash", session: session).complete(prompt: prompt)
        }
    }

    @Test("A model's thinking is never part of the answer")
    func thinking() async throws {
        let session = makeStubSession()
        func answer(_ text: String) async throws -> String {
            let body = try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": "stop", "message": ["content": text]]]])
            StubURLProtocol.handler = { (HTTPURLResponse(url: $0.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body) }
            return try await OpenAICompatibleLLMProvider(baseURL: "https://api.example.com/v1", apiKey: "k", model: "m", session: session)
                .complete(prompt: PromptPair(system: "", user: "x"))
        }
        #expect(try await answer("<think>\nFirst, the user\n</think>\n\nYes.") == "Yes.")
        #expect(try await answer("Explain the <think> tag.") == "Explain the <think> tag.")
        await #expect(throws: OrraError.incompleteResponse) { _ = try await answer("<think>\nFirst, the user") }
    }

    @Test("Local Only blocks every provider that leaves this Mac, for every feature")
    func localOnly() throws {
        let everyKey = Dictionary(
            STTProviderKind.allCases.map { (ProviderFactory.apiKeyAccount(forSTT: $0), "k") }.filter { !$0.0.isEmpty }
            + LLMProviderKind.allCases.map { (ProviderFactory.apiKeyAccount(forLLM: $0), "k") }.filter { !$0.0.isEmpty },
            uniquingKeysWith: { a, _ in a })
        let secrets = InMemorySecretStore(secrets: everyKey)
        func stt(_ kind: STTProviderKind, _ url: String = "", localOnly: Bool = true) throws -> STTProvider {
            var s = OrraSettings(sttProvider: kind, sttCustomBaseURL: url)
            s.localOnly = localOnly
            return try ProviderFactory.makeSTT(settings: s, secrets: secrets)
        }
        func llm(_ kind: LLMProviderKind, _ model: String? = nil, _ url: String = "", localOnly: Bool = true) throws -> [LLMProvider?] {
            var s = OrraSettings(llmProvider: kind, llmModel: model, llmCustomBaseURL: url)
            s.localOnly = localOnly
            let auto = AutocompleteSettings(enabled: true, provider: kind, model: model ?? kind.defaultModel, customBaseURL: url)
            return [try ProviderFactory.makeLLM(settings: s, secrets: secrets),
                    try AutocompleteEngine.makeProvider(settings: auto, localOnly: localOnly, secrets: secrets)]
        }
        for kind in [STTProviderKind.groq, .openAI, .gemini] {
            #expect(throws: OrraError.blockedByLocalOnly(kind.displayName)) { _ = try stt(kind) }
            _ = try stt(kind, localOnly: false)
        }
        #expect(throws: OrraError.self) { _ = try stt(.customOpenAI, "https://stt.example.com/v1") }
        _ = try stt(.customOpenAI, "http://127.0.0.1:9000/v1")
        _ = try stt(.appleSpeech)

        for kind in [LLMProviderKind.groq, .openAI, .anthropic, .gemini, .xAI] {
            #expect(try llm(kind).allSatisfy { $0 == nil })
            #expect(try llm(kind, localOnly: false).allSatisfy { $0 != nil })
        }
        #expect(try llm(.customOpenAI, "m", "https://llm.example.com/v1").allSatisfy { $0 == nil })
        #expect(try llm(.customOpenAI, "m", "https://localhost.example.com/v1").allSatisfy { $0 == nil })
        #expect(try llm(.customOpenAI, "m", "http://localhost:1234/v1").allSatisfy { $0 != nil })
        #expect(try llm(.ollama, "llama3.2").allSatisfy { $0 != nil })
        // Ollama's own server forwards these to its cloud.
        #expect(try llm(.ollama, "gpt-oss:120b-cloud").allSatisfy { $0 == nil })
        #expect(try llm(.ollama, "glm-4.6:cloud").allSatisfy { $0 == nil })

        let old = try JSONDecoder().decode(OrraSettings.self, from: Data("{}".utf8))
        #expect(!old.localOnly && !old.paused)
        var on = OrraSettings()
        on.localOnly = true
        on.paused = true
        let saved = try JSONDecoder().decode(OrraSettings.self, from: JSONEncoder().encode(on))
        #expect(saved.localOnly && saved.paused)
    }

    @Test("Custom API key accounts are scoped by endpoint origin")
    func customKeyOriginScoping() {
        let a = ProviderFactory.apiKeyAccount(forLLM: .customOpenAI, customBaseURL: "https://host-a.example/v1")
        let b = ProviderFactory.apiKeyAccount(forLLM: .customOpenAI, customBaseURL: "https://host-b.example/v1")
        #expect(a != b)
        #expect(a.contains("https://host-a.example"))
    }

    @Test("Custom OpenAI LLM works without API key for localhost LM Studio")
    func keylessLocalCustomLLM() throws {
        var settings = OrraSettings(llmProvider: .customOpenAI, llmModel: "qwen", llmCustomBaseURL: "http://localhost:1234/v1")
        let provider = try ProviderFactory.makeLLM(settings: settings, secrets: InMemorySecretStore(secrets: [:]))
        #expect(provider != nil)

        // Whitespace-only custom URL falls back to default localhost URL
        settings.llmCustomBaseURL = "   "
        let provider2 = try ProviderFactory.makeLLM(settings: settings, secrets: InMemorySecretStore(secrets: [:]))
        #expect(provider2 != nil)
    }

    @Test("Anthropic & Gemini headers and redacted HTTP error handling")
    func anthropicAndGeminiRequests() async throws {
        let session = makeStubSession()

        // Anthropic header & response test
        StubURLProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
            #expect(req.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = Data(#"{"content":[{"type":"text","text":"  Clean output  "}]}"#.utf8)
            return (resp, body)
        }
        let anthropic = AnthropicLLMProvider(apiKey: "sk-ant-test", model: "claude-3-5-haiku-latest", session: session)
        let antResult = try await anthropic.complete(prompt: PromptPair(system: "sys", user: "usr"))
        #expect(antResult == "Clean output")

        // Gemini header, model encoding, and empty-response rejection
        StubURLProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "gem-key")
            #expect(req.url?.absoluteString.contains("models/gemini-2.5-flash:generateContent") == true)
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = Data(#"{"candidates":[{"content":{"parts":[{"text":"   "}]}}]}"#.utf8)
            return (resp, body)
        }
        let gemini = GeminiLLMProvider(apiKey: "gem-key", model: "gemini-2.5-flash", session: session)
        await #expect(throws: OrraError.decodingError("Empty Gemini response.")) {
            _ = try await gemini.complete(prompt: PromptPair(system: "sys", user: "usr"))
        }

        // Redacted 401 error never echoes secret/body back to UI
        StubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (resp, Data("SECRET_ECHO_TOKEN_12345".utf8))
        }
        do {
            _ = try await anthropic.complete(prompt: PromptPair(system: "sys", user: "usr"))
            Issue.record("Expected 401 error")
        } catch let err as OrraError {
            #expect(err.localizedDescription.contains("SECRET_ECHO_TOKEN_12345") == false)
        }
    }

    @Test("OpenAICompatibleSTT and LLM format multipart/JSON requests and reject empty content")
    func openAICompatibleSTTAndLLM() async throws {
        let session = makeStubSession()

        // STT multipart framing + headers
        StubURLProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer gsk-test")
            #expect(req.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/form-data; boundary=") == true)
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"text":"Hello Orra"}"#.utf8))
        }
        let stt = OpenAICompatibleSTTProvider(
            baseURL: "https://api.groq.com/openai/v1",
            apiKey: "gsk-test",
            model: "whisper-large-v3-turbo",
            session: session
        )
        let transcript = try await stt.transcribe(
            audio: AudioCaptureResult(samples: [0, 1]),
            languages: ["en"],
            hintPrompt: "Orra"
        )
        #expect(transcript == "Hello Orra")

        // LLM whitespace-only response rejected
        StubURLProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"choices":[{"message":{"content":"   "}}]}"#.utf8))
        }
        let llm = OpenAICompatibleLLMProvider(
            baseURL: "https://api.openai.com/v1",
            apiKey: "sk-test",
            model: "gpt-4o-mini",
            session: session
        )
        await #expect(throws: OrraError.decodingError("Empty completion response.")) {
            _ = try await llm.complete(prompt: PromptPair(system: "sys", user: "usr"))
        }
    }

    @Test("GeminiAudioSTTProvider sends base64 WAV, validates model ID, rejects empty/blocked, and redacts errors")
    func geminiAudioSTT() async throws {
        let session = makeStubSession()
        let audio = AudioCaptureResult(samples: [0, 100, -100])
        let expectedBase64 = audio.wavData.base64EncodedString()

        StubURLProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "gem-audio-key")
            #expect(req.url?.absoluteString.contains("models/gemini-2.5-flash:generateContent") == true)
            // Verify body actually encodes inlineData WAV + systemInstruction
            let bodyData = req.httpBody ?? req.httpBodyStream.flatMap { stream -> Data? in
                stream.open()
                defer { stream.close() }
                var d = Data()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n > 0 { d.append(buf, count: n) } else { break }
                }
                return d
            } ?? Data()
            let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            let sys = json?["systemInstruction"] as? [String: Any]
            let sysText = ((sys?["parts"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            #expect(sysText.contains("Orra"))
            let contents = json?["contents"] as? [[String: Any]]
            let parts = contents?.first?["parts"] as? [[String: Any]]
            let inlineData = parts?.first?["inlineData"] as? [String: Any]
            #expect(inlineData?["mimeType"] as? String == "audio/wav")
            #expect(inlineData?["data"] as? String == expectedBase64)

            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = Data(#"{"candidates":[{"content":{"parts":[{"text":"  Transcribed by Gemini  "}]}}]}"#.utf8)
            return (resp, body)
        }

        let provider = GeminiAudioSTTProvider(apiKey: "gem-audio-key", model: "gemini-2.5-flash", session: session)
        let text = try await provider.transcribe(audio: audio, languages: ["en"], hintPrompt: "Orra")
        #expect(text == "Transcribed by Gemini")

        // Rejects empty JSON `{}` (no candidates)
        StubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{}".utf8))
        }
        await #expect(throws: OrraError.decodingError("Gemini returned no transcription candidates.")) {
            _ = try await provider.transcribe(audio: audio, languages: [], hintPrompt: nil)
        }

        // Redacts 401 error body
        StubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (resp, Data("LEAKED_GEMINI_KEY_XYZ".utf8))
        }
        do {
            _ = try await provider.transcribe(audio: audio, languages: [], hintPrompt: nil)
            Issue.record("Expected 401 error")
        } catch let err as OrraError {
            #expect(err.localizedDescription.contains("LEAKED_GEMINI_KEY_XYZ") == false)
        }

        // Rejects path traversal / `..` / slashes in model ID
        for badModel in ["../evil/model", "..", ".", "bad model"] {
            let badProvider = GeminiAudioSTTProvider(apiKey: "gem-audio-key", model: badModel, session: session)
            await #expect(throws: OrraError.self) {
                _ = try await badProvider.transcribe(audio: audio, languages: [], hintPrompt: nil)
            }
        }
    }

    @Test("LocalModelManager tracks and deletes Whisper files, and LocalWhisper handles large pipes & cancellation")
    func localModelManagerAndWhisper() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orra-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = LocalModelManager(baseDirectory: dir)
        #expect(manager.isDownloaded(.tinyEn) == false)

        // Missing model throws localModelMissing
        #expect(throws: OrraError.localModelMissing(LocalWhisperModel.tinyEn.rawValue)) {
            _ = try LocalWhisperSTTProvider(modelURL: manager.modelURL(for: .tinyEn), executablePath: "/bin/echo")
        }

        let installedURL = manager.modelURL(for: .tinyEn)
        try Data(repeating: 0x42, count: 1_100_000).write(to: installedURL)
        #expect(manager.isDownloaded(.tinyEn) == true)

        // Execute with /bin/echo (verifies locale normalization en-US -> en)
        let stubProvider = try LocalWhisperSTTProvider(modelURL: installedURL, executablePath: "/bin/echo")
        let output = try await stubProvider.transcribe(
            audio: AudioCaptureResult(samples: [0, 1]),
            languages: ["en-US"],
            hintPrompt: "Orra"
        )
        #expect(output.contains("-l en"))

        // Non-zero exit code throws cleanly
        let failingProvider = try LocalWhisperSTTProvider(modelURL: installedURL, executablePath: "/usr/bin/false")
        await #expect(throws: OrraError.self) {
            _ = try await failingProvider.transcribe(audio: AudioCaptureResult(samples: [0, 1]), languages: [], hintPrompt: nil)
        }

        // Large (>128 KB) stdout + stderr does NOT deadlock
        let spamScript = dir.appendingPathComponent("spam.sh")
        try "#!/bin/sh\npython3 -c 'import sys; sys.stderr.write(\"E\"*131072); sys.stdout.write(\"Hello big pipe\\n\")'\n"
            .write(to: spamScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: spamScript.path)
        let pipeProvider = try LocalWhisperSTTProvider(modelURL: installedURL, executablePath: spamScript.path)
        let pipeOut = try await pipeProvider.transcribe(audio: AudioCaptureResult(samples: [0, 1]), languages: [], hintPrompt: nil)
        #expect(pipeOut == "Hello big pipe")

        // Task cancellation terminates a sleeping subprocess promptly
        let sleepScript = dir.appendingPathComponent("hang.sh")
        try "#!/bin/sh\nsleep 30\n".write(to: sleepScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sleepScript.path)
        let hangProvider = try LocalWhisperSTTProvider(modelURL: installedURL, executablePath: sleepScript.path)
        let cancelTask = Task {
            try await hangProvider.transcribe(audio: AudioCaptureResult(samples: [0, 1]), languages: [], hintPrompt: nil)
        }
        try await Task.sleep(for: .milliseconds(100))
        cancelTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelTask.value
        }

        try manager.deleteModel(.tinyEn)
        #expect(manager.isDownloaded(.tinyEn) == false)
    }

    @Test("ProviderFactory creates AppleSpeech and Gemini STT providers cleanly")
    func factoryLocalAndGemini() throws {
        let appleSettings = OrraSettings(sttProvider: .appleSpeech)
        let appleSTT = try ProviderFactory.makeSTT(settings: appleSettings, secrets: InMemorySecretStore(secrets: [:]))
        #expect(appleSTT is AppleSpeechSTTProvider)

        let geminiSettings = OrraSettings(sttProvider: .gemini, sttModel: "gemini-2.5-flash")
        #expect(throws: OrraError.missingAPIKey(STTProviderKind.gemini.displayName)) {
            _ = try ProviderFactory.makeSTT(settings: geminiSettings, secrets: InMemorySecretStore(secrets: [:]))
        }
        let geminiSTT = try ProviderFactory.makeSTT(
            settings: geminiSettings,
            secrets: InMemorySecretStore(secrets: ["api_key_gemini": "gem-123"])
        )
        #expect(geminiSTT is GeminiAudioSTTProvider)
    }
}

extension ProviderTests {
    @Test("Managed installs verify the snapshot, skip unchanged data and replace atomically")
    func managedLifecycle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let binary = Data("signed helper".utf8)
        let hash = SHA256.hash(data: binary).map { String(format: "%02x", $0) }.joined()
        let catalog = EngineCatalog(files: ["llama-completion": .init(sha256: hash, size: Int64(binary.count))],
                                    source: URL(string: "https://github.com/example/releases/download/v1")!)
        let manager = LocalModelManager(baseDirectory: root, session: makeStubSession(), catalog: catalog)
        let revision = String(repeating: "b", count: 40)
        let file = ManagedModel.gemma.id + ".gguf"
        let target = root.appendingPathComponent(ManagedModel.gemma.id).appendingPathComponent(file)
        let old = Data(repeating: 1, count: 1_100_000)
        let new = Data(repeating: 2, count: old.count)
        func stub(_ expected: Data, content: Data?, status: Int = 200, engine: Data? = nil) {
            let hash = SHA256.hash(data: expected).map { String(format: "%02x", $0) }.joined()
            let metadata = Data("""
            {"sha":"\(revision)","siblings":[{"rfilename":"\(file)","size":\(expected.count),"blobId":"x","lfs":{"sha256":"\(hash)"}}]}
            """.utf8)
            StubURLProtocol.handler = { request in
                let url = request.url!
                if url.host == "github.com" {
                    #expect(url.lastPathComponent == "llama-completion")
                    return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, try #require(engine))
                }
                if url.path.hasPrefix("/api/models/") {
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, metadata)
                }
                #expect(url.path.hasSuffix("/resolve/\(revision)/\(file)"))
                return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, try #require(content))
            }
        }
        stub(old, content: nil, engine: Data(repeating: 0, count: binary.count))
        await #expect(throws: OrraError.self) { _ = try await manager.install(.gemma) { _ in } }
        #expect(!manager.hasEngine(.gemma))
        stub(old, content: nil, status: 206, engine: binary)
        await #expect(throws: OrraError.self) { _ = try await manager.install(.gemma) { _ in } }
        #expect(!manager.hasEngine(.gemma))
        stub(old, content: old, engine: binary)
        let first = try await manager.install(.gemma) { _ in }
        #expect(first && manager.installed(.gemma))
        #expect(manager.hasEngine(.qwen))
        let helper = try manager.verifiedEngine(.gemma)
        try Data(repeating: 1, count: binary.count).write(to: helper)
        #expect(throws: OrraError.self) { try manager.verifiedEngine(.gemma) }
        stub(old, content: nil, engine: binary)
        let repaired = try await manager.install(.gemma) { _ in }
        #expect(repaired)
        #expect(try manager.verifiedEngine(.qwen) == helper)
        stub(old, content: nil)
        let unchanged = try await manager.install(.gemma) { _ in }
        #expect(!unchanged)
        stub(new, content: old)
        await #expect(throws: OrraError.self) { _ = try await manager.install(.gemma) { _ in } }
        stub(new, content: new, status: 206)
        await #expect(throws: OrraError.self) { _ = try await manager.install(.gemma) { _ in } }
        #expect(try Data(contentsOf: target) == old)
        stub(new, content: new)
        let cancelled = Task { try await manager.install(.gemma) { _ in } }
        cancelled.cancel()
        await #expect(throws: (any Error).self) { _ = try await cancelled.value }
        #expect(try Data(contentsOf: target) == old)
        let updated = try await manager.install(.gemma) { _ in }
        #expect(updated)
        #expect(try Data(contentsOf: target) == new)
        let extra = target.deletingLastPathComponent().appendingPathComponent("personal-notes.txt")
        try Data("keep".utf8).write(to: extra)
        #expect(throws: OrraError.self) { try manager.remove(.gemma) }
        #expect(try Data(contentsOf: extra) == Data("keep".utf8))
        try FileManager.default.removeItem(at: extra)
        let other = manager.location(.qwen)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try old.write(to: other.appendingPathComponent(ManagedModel.qwen.files[0]))
        try manager.remove(.gemma)
        #expect(!manager.installed(.gemma))
        #expect(manager.hasEngine(.qwen))
        try manager.remove(.qwen)
        #expect(!manager.hasEngine(.gemma))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [".engines"])
    }

    @Test("Managed providers never interpret model IDs as paths or fall back to cloud")
    func managedSettings() throws {
        let store = InMemorySecretStore(secrets: [:])
        let settings = OrraSettings(sttProvider: .parakeet, llmProvider: .managed, llmModel: "../external")
        let decoded = try JSONDecoder().decode(OrraSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.sttProvider.isLocal)
        #expect(!decoded.llmProvider.requiresAPIKey)
        #expect(throws: OrraError.localModelMissing("../external")) {
            _ = try ProviderFactory.makeLLM(settings: decoded, secrets: store)
        }
        let manager = LocalModelManager(baseDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        #expect(throws: OrraError.localModelMissing(ManagedModel.parakeet.title)) {
            _ = try ProviderFactory.makeSTT(settings: decoded, secrets: store, modelManager: manager)
        }
    }

    @Test("TinyASR installs nested HF files flat, passes language and context to tinyasr-cli, and cleans up")
    func tinyasrLifecycleAndTranscribe() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = Data("""
        #!/bin/sh
        model=""
        vad=""
        lang=""
        ctx=""
        for arg in "$@"; do
          case "$arg" in
            --model=*) model="${arg#--model=}" ;;
            --vad=*) vad="${arg#--vad=}" ;;
            --lang=*) lang="${arg#--lang=}" ;;
            --context-file=*) ctx="$(cat "${arg#--context-file=}")" ;;
          esac
        done
        [ -f "$model" ] && [ -f "$vad" ] || exit 1
        printf '{"text":"%s:%s"}\n' "$lang" "$ctx"
        """.utf8)
        let scriptHash = SHA256.hash(data: script).map { String(format: "%02x", $0) }.joined()
        let catalog = EngineCatalog(
            files: ["tinyasr-cli": .init(sha256: scriptHash, size: Int64(script.count))],
            source: URL(string: "https://github.com/example/releases/download/v1")!
        )
        let manager = LocalModelManager(baseDirectory: root, session: makeStubSession(), catalog: catalog)
        let revision = String(repeating: "c", count: 40)
        let asrData = Data(repeating: 3, count: 1_100_000)
        let vadData = Data(repeating: 4, count: 1_050_000)
        let asrHash = SHA256.hash(data: asrData).map { String(format: "%02x", $0) }.joined()
        let vadHash = SHA256.hash(data: vadData).map { String(format: "%02x", $0) }.joined()
        let metadata = Data("""
        {"sha":"\(revision)","siblings":[
          {"rfilename":"models/en-ru-uk.tzf.gz","size":\(asrData.count),"blobId":"a","lfs":{"sha256":"\(asrHash)"}},
          {"rfilename":"models/silero_vad.onnx.gz","size":\(vadData.count),"blobId":"b","lfs":{"sha256":"\(vadHash)"}}
        ]}
        """.utf8)
        StubURLProtocol.handler = { request in
            let url = request.url!
            if url.host == "github.com" {
                #expect(url.lastPathComponent == "tinyasr-cli")
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, script)
            }
            if url.path.hasPrefix("/api/models/") {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, metadata)
            }
            if url.path.hasSuffix("/models/en-ru-uk.tzf.gz") {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, asrData)
            }
            if url.path.hasSuffix("/models/silero_vad.onnx.gz") {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, vadData)
            }
            Issue.record("Unexpected URL: \(url)")
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let changed = try await manager.install(.tinyasr) { _ in }
        #expect(changed && manager.installed(.tinyasr) && manager.hasEngine(.tinyasr))
        let unchanged = try await manager.install(.tinyasr) { _ in }
        #expect(!unchanged)
        #expect(ModelProbe.speech(.tinyasr, ManagedModel.tinyasr.id, "", ["en"]).managed == .tinyasr)
        #expect(STTProviderKind.tinyasr.isLocal)

        let settings = OrraSettings(sttProvider: .tinyasr, sttModel: ManagedModel.tinyasr.id)
        let provider = try ProviderFactory.makeSTT(settings: settings, secrets: InMemorySecretStore(secrets: [:]), modelManager: manager)
        let text = try await provider.transcribe(
            audio: AudioCaptureResult(samples: Array(repeating: 0, count: 1600)),
            languages: ["ru-RU"],
            hintPrompt: "Orra PostgreSQL"
        )
        #expect(text == "ru:Orra PostgreSQL")

        try manager.remove(.tinyasr)
        #expect(!manager.installed(.tinyasr) && !manager.hasEngine(.tinyasr))
    }
}

extension ProviderTests {
    @Test("Readiness requires all enabled models, deduplicates shared engines and ignores disabled autocomplete")
    func readiness() throws {
        var settings = OrraSettings()
        #expect(settings.sttProvider == .appleSpeech && settings.sttModel == "on-device")
        #expect(settings.llmProvider == .none && settings.llmModel.isEmpty)
        #expect(settings.requiredModels.count == 1)
        settings = OrraSettings(sttProvider: .parakeet, llmProvider: .managed)
        let secrets = InMemorySecretStore(secrets: [:])
        let probes = settings.requiredModels.keys
        #expect(probes.count == 2)
        #expect(probes.allSatisfy { $0.configurationIssue(available: [], secrets: secrets) != nil })
        #expect(probes.allSatisfy { $0.configurationIssue(available: [.parakeet, .gemma], secrets: secrets) == nil })
        settings.autocomplete = AutocompleteSettings(enabled: true, provider: .managed, model: ManagedModel.gemma.id)
        #expect(settings.requiredModels.count == 2)
        settings.autocomplete.model = "   "
        #expect(settings.requiredModels.count == 3)
        #expect(settings.requiredModels.keys.compactMap { $0.configurationIssue(available: [.parakeet, .gemma], secrets: secrets) }.count == 1)
        settings.autocomplete.provider = .none
        #expect(settings.requiredModels.keys.contains { $0.configurationIssue(available: [.parakeet, .gemma], secrets: secrets) != nil })
        let cloud = ModelProbe.text(.groq, "selected", "")
        #expect(cloud.needsConsent && cloud.configurationIssue(available: [], secrets: secrets) != nil)
    }

    @Test("A model file without the pinned runtime cannot pass the actual model check")
    func missingRuntime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = LocalModelManager(baseDirectory: root)
        let model = ManagedModel.gemma
        try FileManager.default.createDirectory(at: manager.location(model), withIntermediateDirectories: true)
        try Data(repeating: 0, count: 1_100_000).write(to: manager.file(model.files[0], for: model))
        #expect(manager.installed(model) && !manager.hasEngine(model))
        await #expect(throws: OrraError.self) {
            try await ModelProbe.text(.managed, model.id, "").run(localOnly: true, secrets: InMemorySecretStore(secrets: [:]), manager: manager)
        }
    }
}
