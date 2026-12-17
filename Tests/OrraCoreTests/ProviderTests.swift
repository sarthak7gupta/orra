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
        let transcript = try await stt.transcribe(wavData: WAVEncoder.encode(samples: [0, 1]), language: "en", hintPrompt: "Orra")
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
}
