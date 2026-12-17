import Foundation

public protocol STTProvider: Sendable {
    func transcribe(
        wavData: Data,
        language: String?,
        hintPrompt: String?
    ) async throws -> String
}

public protocol LLMProvider: Sendable {
    func complete(prompt: PromptPair) async throws -> String
}

// MARK: - OpenAI-Compatible STT (Groq Whisper, OpenAI, Custom)

public struct OpenAICompatibleSTTProvider: STTProvider {
    public let baseURL: String
    public let apiKey: String
    public let model: String
    private let session: URLSession

    public init(baseURL: String, apiKey: String, model: String, session: URLSession = .shared) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        self.apiKey = apiKey
        self.model = model
        self.session = session
    }

    public func transcribe(
        wavData: Data,
        language: String?,
        hintPrompt: String?
    ) async throws -> String {
        guard let url = URL(string: "\(baseURL)/audio/transcriptions") else {
            throw OrraError.invalidEndpoint("\(baseURL)/audio/transcriptions")
        }

        let boundary = "OrraBoundary-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("model", model)
        appendField("response_format", "json")
        if let language, !language.isEmpty {
            appendField("language", language)
        }
        if let hintPrompt, !hintPrompt.isEmpty {
            appendField("prompt", hintPrompt)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        request.httpBody = body

        let (data, response) = try await perform(request)
        try validateHTTP(response: response, data: data)

        struct WhisperResponse: Decodable { let text: String }
        do {
            return try JSONDecoder().decode(WhisperResponse.self, from: data).text
        } catch {
            throw OrraError.decodingError(error.localizedDescription)
        }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch {
            throw OrraError.networkError(error.localizedDescription)
        }
    }
}

// MARK: - OpenAI-Compatible LLM (Groq, OpenAI, xAI Grok, Ollama, LM Studio, OpenRouter)

public struct OpenAICompatibleLLMProvider: LLMProvider {
    public let baseURL: String
    public let apiKey: String
    public let model: String
    private let session: URLSession

    public init(baseURL: String, apiKey: String, model: String, session: URLSession = .shared) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        self.apiKey = apiKey
        self.model = model
        self.session = session
    }

    public func complete(prompt: PromptPair) async throws -> String {
        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            throw OrraError.invalidEndpoint("\(baseURL)/chat/completions")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        struct ChatRequest: Encodable {
            struct Message: Encodable { let role: String; let content: String }
            let model: String
            let temperature: Double
            let messages: [Message]
        }

        let payload = ChatRequest(
            model: model,
            temperature: 0.1,
            messages: [
                .init(role: "system", content: prompt.system),
                .init(role: "user", content: prompt.user)
            ]
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await perform(request)
        try validateHTTP(response: response, data: data)

        struct ChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
            }
            let choices: [Choice]
        }

        do {
            let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
            guard let text = decoded.choices.first?.message.content else {
                throw OrraError.decodingError("Empty completion response.")
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let err as OrraError {
            throw err
        } catch {
            throw OrraError.decodingError(error.localizedDescription)
        }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch {
            throw OrraError.networkError(error.localizedDescription)
        }
    }
}

// MARK: - Anthropic Claude Messages Provider

public struct AnthropicLLMProvider: LLMProvider {
    public let baseURL: String
    public let apiKey: String
    public let model: String
    private let session: URLSession

    public init(
        baseURL: String = LLMProviderKind.anthropic.defaultBaseURL,
        apiKey: String,
        model: String,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        self.apiKey = apiKey
        self.model = model
        self.session = session
    }

    public func complete(prompt: PromptPair) async throws -> String {
        guard let url = URL(string: "\(baseURL)/messages") else {
            throw OrraError.invalidEndpoint("\(baseURL)/messages")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        struct AnthropicRequest: Encodable {
            struct Message: Encodable { let role: String; let content: String }
            let model: String
            let max_tokens: Int
            let temperature: Double
            let system: String
            let messages: [Message]
        }

        let payload = AnthropicRequest(
            model: model,
            max_tokens: 2048,
            temperature: 0.1,
            system: prompt.system,
            messages: [.init(role: "user", content: prompt.user)]
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OrraError.networkError(error.localizedDescription)
        }
        try validateHTTP(response: response, data: data)

        struct AnthropicResponse: Decodable {
            struct ContentBlock: Decodable { let type: String; let text: String? }
            let content: [ContentBlock]
        }

        do {
            let decoded = try JSONDecoder().decode(AnthropicResponse.self, from: data)
            let text = decoded.content.compactMap(\.text).joined()
            guard !text.isEmpty else {
                throw OrraError.decodingError("Empty Anthropic response.")
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let err as OrraError {
            throw err
        } catch {
            throw OrraError.decodingError(error.localizedDescription)
        }
    }
}

// MARK: - Google Gemini Provider

public struct GeminiLLMProvider: LLMProvider {
    public let baseURL: String
    public let apiKey: String
    public let model: String
    private let session: URLSession

    public init(
        baseURL: String = LLMProviderKind.gemini.defaultBaseURL,
        apiKey: String,
        model: String,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        self.apiKey = apiKey
        self.model = model
        self.session = session
    }

    public func complete(prompt: PromptPair) async throws -> String {
        guard let url = URL(string: "\(baseURL)/models/\(model):generateContent") else {
            throw OrraError.invalidEndpoint("\(baseURL)/models/\(model):generateContent")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        struct GeminiRequest: Encodable {
            struct Part: Encodable { let text: String }
            struct Content: Encodable { let parts: [Part] }
            struct GenerationConfig: Encodable { let temperature: Double }
            let systemInstruction: Content
            let contents: [Content]
            let generationConfig: GenerationConfig
        }

        let payload = GeminiRequest(
            systemInstruction: .init(parts: [.init(text: prompt.system)]),
            contents: [.init(parts: [.init(text: prompt.user)])],
            generationConfig: .init(temperature: 0.1)
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OrraError.networkError(error.localizedDescription)
        }
        try validateHTTP(response: response, data: data)

        struct GeminiResponse: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable {
                    struct Part: Decodable { let text: String? }
                    let parts: [Part]?
                }
                let content: Content?
            }
            let candidates: [Candidate]?
        }

        do {
            let decoded = try JSONDecoder().decode(GeminiResponse.self, from: data)
            let text = decoded.candidates?.first?.content?.parts?.compactMap(\.text).joined() ?? ""
            guard !text.isEmpty else {
                throw OrraError.decodingError("Empty Gemini response.")
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let err as OrraError {
            throw err
        } catch {
            throw OrraError.decodingError(error.localizedDescription)
        }
    }
}

// MARK: - Provider Factory & Orchestrator

public enum ProviderFactory {
    public static func apiKeyAccount(forSTT kind: STTProviderKind) -> String {
        switch kind {
        case .groq: return "api_key_groq"
        case .openAI: return "api_key_openai"
        case .customOpenAI: return "api_key_custom_stt"
        }
    }

    public static func apiKeyAccount(forLLM kind: LLMProviderKind) -> String {
        switch kind {
        case .none: return ""
        case .groq: return "api_key_groq"
        case .openAI: return "api_key_openai"
        case .anthropic: return "api_key_anthropic"
        case .gemini: return "api_key_gemini"
        case .xAI: return "api_key_xai"
        case .ollama: return "api_key_ollama"
        case .customOpenAI: return "api_key_custom_llm"
        }
    }

    public static func makeSTT(settings: OrraSettings, secrets: SecretStoring) throws -> STTProvider {
        let keyAccount = apiKeyAccount(forSTT: settings.sttProvider)
        let key = secrets.readSecret(forKey: keyAccount) ?? ""
        if settings.sttProvider != .customOpenAI && key.isEmpty {
            throw OrraError.missingAPIKey(settings.sttProvider.displayName)
        }
        let baseURL = settings.sttProvider == .customOpenAI && !settings.sttCustomBaseURL.isEmpty
            ? settings.sttCustomBaseURL
            : settings.sttProvider.defaultBaseURL
        let model = settings.sttModel.isEmpty ? settings.sttProvider.defaultModel : settings.sttModel
        return OpenAICompatibleSTTProvider(baseURL: baseURL, apiKey: key, model: model)
    }

    public static func makeLLM(settings: OrraSettings, secrets: SecretStoring) throws -> LLMProvider? {
        guard settings.llmProvider != .none else { return nil }
        let keyAccount = apiKeyAccount(forLLM: settings.llmProvider)
        let key = secrets.readSecret(forKey: keyAccount) ?? ""
        if settings.llmProvider.requiresAPIKey && key.isEmpty {
            throw OrraError.missingAPIKey(settings.llmProvider.displayName)
        }
        let baseURL = settings.llmProvider == .customOpenAI && !settings.llmCustomBaseURL.isEmpty
            ? settings.llmCustomBaseURL
            : settings.llmProvider.defaultBaseURL
        let model = settings.llmModel.isEmpty ? settings.llmProvider.defaultModel : settings.llmModel

        switch settings.llmProvider {
        case .none:
            return nil
        case .anthropic:
            return AnthropicLLMProvider(baseURL: baseURL, apiKey: key, model: model)
        case .gemini:
            return GeminiLLMProvider(baseURL: baseURL, apiKey: key, model: model)
        case .groq, .openAI, .xAI, .ollama, .customOpenAI:
            return OpenAICompatibleLLMProvider(baseURL: baseURL, apiKey: key, model: model)
        }
    }
}

public struct DictationProcessor: Sendable {
    public init() {}

    public func process(
        audio: AudioCaptureResult,
        settings: OrraSettings,
        stt: STTProvider,
        llm: LLMProvider?,
        selectedText: String? = nil,
        activeAppName: String? = nil
    ) async throws -> PipelineResult {
        let hint = TextPipeline.buildSTTHintPrompt(dictionary: settings.dictionary)
        let rawTranscript = try await stt.transcribe(
            wavData: audio.wavData,
            language: settings.language.isEmpty ? nil : settings.language,
            hintPrompt: hint
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        guard !rawTranscript.isEmpty else {
            return PipelineResult(
                rawTranscript: "",
                finalText: "",
                shouldPressEnter: false,
                wasCommandMode: false,
                durationSeconds: audio.durationSeconds
            )
        }

        // Check Command Mode ("Hey Orra, ...")
        if let commandMatch = TextPipeline.detectCommandMode(
            transcript: rawTranscript,
            wakePhrase: settings.wakePhrase
        ), let llm {
            let prompt = TextPipeline.buildCommandModePrompt(
                instruction: commandMatch.instruction,
                selectedText: selectedText,
                activeAppName: activeAppName
            )
            let rewritten = try await llm.complete(prompt: prompt)
            return PipelineResult(
                rawTranscript: rawTranscript,
                finalText: rewritten,
                shouldPressEnter: false,
                wasCommandMode: true,
                durationSeconds: audio.durationSeconds
            )
        }

        // Standard dictation path: voice commands -> optional LLM cleanup -> dictionary -> snippets.
        let (afterCommands, shouldPressEnter) = TextPipeline.applyVoiceCommands(rawTranscript)
        var processed = afterCommands

        if settings.style != .raw, let llm, !processed.isEmpty {
            let prompt = TextPipeline.buildCleanupPrompt(
                transcript: processed,
                style: settings.style,
                customStylePrompt: settings.customStylePrompt,
                dictionary: settings.dictionary,
                activeAppName: activeAppName
            )
            processed = try await llm.complete(prompt: prompt)
        }

        processed = TextPipeline.applyDictionary(processed, entries: settings.dictionary)
        processed = TextPipeline.applySnippets(processed, snippets: settings.snippets)

        return PipelineResult(
            rawTranscript: rawTranscript,
            finalText: processed,
            shouldPressEnter: shouldPressEnter,
            wasCommandMode: false,
            durationSeconds: audio.durationSeconds
        )
    }
}

private func validateHTTP(response: URLResponse, data: Data) throws {
    guard let http = response as? HTTPURLResponse else {
        throw OrraError.networkError("Invalid HTTP response.")
    }
    guard (200...299).contains(http.statusCode) else {
        let message = String(data: data, encoding: .utf8)?.prefix(400) ?? "Unknown error"
        throw OrraError.apiError(statusCode: http.statusCode, message: String(message))
    }
}
