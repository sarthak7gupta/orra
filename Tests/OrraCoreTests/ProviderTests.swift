import Foundation
import OrraCore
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

private struct InMemorySecretStore: SecretStoring {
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
            language: "en",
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
        let text = try await provider.transcribe(audio: audio, language: "en", hintPrompt: "Orra")
        #expect(text == "Transcribed by Gemini")

        // Rejects empty JSON `{}` (no candidates)
        StubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{}".utf8))
        }
        await #expect(throws: OrraError.decodingError("Gemini returned no transcription candidates.")) {
            _ = try await provider.transcribe(audio: audio, language: nil, hintPrompt: nil)
        }

        // Redacts 401 error body
        StubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (resp, Data("LEAKED_GEMINI_KEY_XYZ".utf8))
        }
        do {
            _ = try await provider.transcribe(audio: audio, language: nil, hintPrompt: nil)
            Issue.record("Expected 401 error")
        } catch let err as OrraError {
            #expect(err.localizedDescription.contains("LEAKED_GEMINI_KEY_XYZ") == false)
        }

        // Rejects path traversal / `..` / slashes in model ID
        for badModel in ["../evil/model", "..", ".", "bad model"] {
            let badProvider = GeminiAudioSTTProvider(apiKey: "gem-audio-key", model: badModel, session: session)
            await #expect(throws: OrraError.self) {
                _ = try await badProvider.transcribe(audio: audio, language: nil, hintPrompt: nil)
            }
        }
    }

    @Test("LocalModelManager downloads atomically, verifies HTTP 200 & SHA-256, and LocalWhisper handles large pipes & cancellation")
    func localModelManagerAndWhisper() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orra-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let session = makeStubSession()
        let manager = LocalModelManager(baseDirectory: dir, session: session)
        #expect(manager.isDownloaded(.tinyEn) == false)

        // Missing model throws localModelMissing
        #expect(throws: OrraError.localModelMissing(LocalWhisperModel.tinyEn.rawValue)) {
            _ = try LocalWhisperSTTProvider(modelURL: manager.modelURL(for: .tinyEn), executablePath: "/bin/echo")
        }

        // HTTP 206 Partial Content is rejected and leaves no .part files
        StubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 206, httpVersion: nil, headerFields: nil)!
            return (resp, Data(repeating: 0xAA, count: 1024))
        }
        await #expect(throws: OrraError.self) {
            _ = try await manager.download(.tinyEn, minimumBytes: 100)
        }
        let leftoverAfter206 = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        #expect(leftoverAfter206.isEmpty)

        // SHA-256 mismatch is rejected
        let payload = Data(repeating: 0x42, count: 1_100_000)
        StubURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, payload)
        }
        await #expect(throws: OrraError.self) {
            _ = try await manager.download(.tinyEn, expectedSHA256: "0000000000000000000000000000000000000000000000000000000000000000")
        }

        // Valid download installs atomically and reports 1.0 progress
        final class ProgressFlag: @unchecked Sendable {
            private let lock = NSLock()
            var sawFinal = false
            func markFinal() { lock.lock(); sawFinal = true; lock.unlock() }
        }
        let flag = ProgressFlag()
        let installedURL = try await manager.download(.tinyEn) { p in
            if p >= 1.0 { flag.markFinal() }
        }
        #expect(flag.sawFinal == true)
        #expect(manager.isDownloaded(.tinyEn) == true)

        // Execute with /bin/echo (verifies locale normalization en-US -> en)
        let stubProvider = try LocalWhisperSTTProvider(modelURL: installedURL, executablePath: "/bin/echo")
        let output = try await stubProvider.transcribe(
            audio: AudioCaptureResult(samples: [0, 1]),
            language: "en-US",
            hintPrompt: "Orra"
        )
        #expect(output.contains("-l en"))

        // Non-zero exit code throws cleanly
        let failingProvider = try LocalWhisperSTTProvider(modelURL: installedURL, executablePath: "/usr/bin/false")
        await #expect(throws: OrraError.self) {
            _ = try await failingProvider.transcribe(audio: AudioCaptureResult(samples: [0, 1]), language: nil, hintPrompt: nil)
        }

        // Large (>128 KB) stdout + stderr does NOT deadlock
        let spamScript = dir.appendingPathComponent("spam.sh")
        try "#!/bin/sh\npython3 -c 'import sys; sys.stderr.write(\"E\"*131072); sys.stdout.write(\"Hello big pipe\\n\")'\n"
            .write(to: spamScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: spamScript.path)
        let pipeProvider = try LocalWhisperSTTProvider(modelURL: installedURL, executablePath: spamScript.path)
        let pipeOut = try await pipeProvider.transcribe(audio: AudioCaptureResult(samples: [0, 1]), language: nil, hintPrompt: nil)
        #expect(pipeOut == "Hello big pipe")

        // Task cancellation terminates a sleeping subprocess promptly
        let sleepScript = dir.appendingPathComponent("hang.sh")
        try "#!/bin/sh\nsleep 30\n".write(to: sleepScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sleepScript.path)
        let hangProvider = try LocalWhisperSTTProvider(modelURL: installedURL, executablePath: sleepScript.path)
        let cancelTask = Task {
            try await hangProvider.transcribe(audio: AudioCaptureResult(samples: [0, 1]), language: nil, hintPrompt: nil)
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
