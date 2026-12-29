import Foundation

public protocol STTProvider: Sendable {
    func transcribe(
        audio: AudioCaptureResult,
        languages: [String],
        hintPrompt: String?
    ) async throws -> String
}

public protocol LLMProvider: Sendable {
    func complete(prompt: PromptPair) async throws -> String
}

// MARK: - Endpoint Validation

public enum EndpointValidator {
    /// Validates and normalizes an API base URL.
    /// Enforces `https://` for all remote hosts; allows `http://` only for loopback (`localhost`, `127.0.0.1`, `::1`).
    /// Rejects embedded credentials, query strings, fragments, and non-HTTP(S) schemes like `file://`.
    public static func validatedBaseURL(_ raw: String) throws -> URL {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            throw OrraError.invalidEndpoint("URL must include a valid scheme and host.")
        }

        guard components.user == nil, components.password == nil else {
            throw OrraError.invalidEndpoint("URL must not embed credentials.")
        }

        guard components.query == nil, components.fragment == nil else {
            throw OrraError.invalidEndpoint("Base URL must not include query strings or fragments.")
        }

        let isLoopback = Self.isLoopback(host)
        if scheme == "https" {
            // Allowed for any host.
        } else if scheme == "http", isLoopback {
            // Allowed only for local loopback servers (Ollama, LM Studio, local Whisper).
        } else {
            throw OrraError.invalidEndpoint("Remote endpoints must use HTTPS (HTTP is only allowed for localhost).")
        }

        guard let url = components.url else {
            throw OrraError.invalidEndpoint("Malformed endpoint URL.")
        }
        return url
    }

    private static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    /// True for a server on this Mac. Ollama runs `:cloud` and `-cloud` models on its own servers, so those do not count.
    static func staysOnMac(model: String, endpoint: String, fallback: String) -> Bool {
        let custom = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = try? validatedBaseURL(custom.isEmpty ? fallback : custom).host?.lowercased() else { return false }
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return isLoopback(host) && !name.hasSuffix(":cloud") && !name.hasSuffix("-cloud")
    }

    /// Validates a Gemini model identifier (rejects empty, `.`, `..`, slashes, or spaces).
    public static func isValidGeminiModelID(_ model: String) -> Bool {
        guard !model.isEmpty, model != ".", model != "..", !model.contains("..") else {
            return false
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        return model.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Returns a stable origin identifier (e.g. `https://api.example.com:8443`) for scoping custom API keys.
    public static func originKey(for rawURL: String) -> String? {
        guard let url = try? validatedBaseURL(rawURL),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased() else {
            return nil
        }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }
}

// MARK: - Provider Session

/// A redirect would forward the key headers, audio and text to a host the user never approved.
final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension URLSession {
    /// For requests that carry a key or user content: nothing cached on disk, no redirects.
    public static let provider = URLSession(configuration: .ephemeral, delegate: RedirectRefuser(), delegateQueue: nil)
}

// MARK: - OpenAI-Compatible STT (Groq Whisper, OpenAI, Custom)

public struct OpenAICompatibleSTTProvider: STTProvider {
    public let baseURL: String
    public let apiKey: String
    public let model: String
    private let session: URLSession

    public init(baseURL: String, apiKey: String, model: String, session: URLSession = .provider) {
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    public func transcribe(
        audio: AudioCaptureResult,
        languages: [String],
        hintPrompt: String?
    ) async throws -> String {
        let base = try EndpointValidator.validatedBaseURL(baseURL)
        let url = base.appendingPathComponent("audio/transcriptions")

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
        // The API takes one language. With several, it detects.
        if languages.count == 1 {
            appendField("language", SpeechLanguage.base(languages[0]))
        }
        if let hintPrompt = hintPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !hintPrompt.isEmpty {
            appendField("prompt", hintPrompt)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(audio.wavData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        request.httpBody = body

        let (data, response) = try await perform(request)
        try validateHTTP(response: response)

        struct WhisperResponse: Decodable { let text: String }
        do {
            return try JSONDecoder().decode(WhisperResponse.self, from: data).text
        } catch {
            throw OrraError.decodingError("Unexpected transcription payload.")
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

    public init(baseURL: String, apiKey: String, model: String, session: URLSession = .provider) {
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    public func complete(prompt: PromptPair) async throws -> String {
        let base = try EndpointValidator.validatedBaseURL(baseURL)
        let url = base.appendingPathComponent("chat/completions")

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
        try validateHTTP(response: response)

        struct ChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
                let finish_reason: String?
            }
            let choices: [Choice]
        }

        do {
            let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
            if decoded.choices.first?.finish_reason == "length" { throw OrraError.incompleteResponse }
            let trimmed = try (decoded.choices.first?.message.content ?? "").withoutThinking()
            guard !trimmed.isEmpty else {
                throw OrraError.decodingError("Empty completion response.")
            }
            return trimmed
        } catch let err as OrraError {
            throw err
        } catch {
            throw OrraError.decodingError("Unexpected chat completion payload.")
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
        session: URLSession = .provider
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    public func complete(prompt: PromptPair) async throws -> String {
        let base = try EndpointValidator.validatedBaseURL(baseURL)
        let url = base.appendingPathComponent("messages")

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
        try validateHTTP(response: response)

        struct AnthropicResponse: Decodable {
            struct ContentBlock: Decodable { let type: String; let text: String? }
            let content: [ContentBlock]
            let stop_reason: String?
        }

        do {
            let decoded = try JSONDecoder().decode(AnthropicResponse.self, from: data)
            if decoded.stop_reason == "max_tokens" { throw OrraError.incompleteResponse }
            let trimmed = decoded.content.compactMap(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw OrraError.decodingError("Empty Anthropic response.")
            }
            return trimmed
        } catch let err as OrraError {
            throw err
        } catch {
            throw OrraError.decodingError("Unexpected Anthropic payload.")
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
        session: URLSession = .provider
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    public func complete(prompt: PromptPair) async throws -> String {
        let base = try EndpointValidator.validatedBaseURL(baseURL)
        guard EndpointValidator.isValidGeminiModelID(model) else {
            throw OrraError.invalidEndpoint("Invalid Gemini model identifier.")
        }
        let url = base.appendingPathComponent("models/\(model):generateContent")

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
        try validateHTTP(response: response)

        struct GeminiResponse: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable {
                    struct Part: Decodable { let text: String? }
                    let parts: [Part]?
                }
                let content: Content?
                let finishReason: String?
            }
            let candidates: [Candidate]?
        }

        do {
            let decoded = try JSONDecoder().decode(GeminiResponse.self, from: data)
            if decoded.candidates?.first?.finishReason == "MAX_TOKENS" { throw OrraError.incompleteResponse }
            let trimmed = (decoded.candidates?.first?.content?.parts?.compactMap(\.text).joined() ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw OrraError.decodingError("Empty Gemini response.")
            }
            return trimmed
        } catch let err as OrraError {
            throw err
        } catch {
            throw OrraError.decodingError("Unexpected Gemini payload.")
        }
    }
}

// MARK: - Provider Factory & Orchestrator

public enum ProviderFactory {
    public static func apiKeyAccount(forSTT kind: STTProviderKind, customBaseURL: String = "") -> String {
        switch kind {
        case .appleSpeech, .localWhisper, .parakeet, .tinyasr: return ""
        case .groq: return "api_key_groq"
        case .openAI: return "api_key_openai"
        case .gemini: return "api_key_gemini"
        case .customOpenAI:
            let effective = customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? kind.defaultBaseURL
                : customBaseURL
            let origin = EndpointValidator.originKey(for: effective) ?? "invalid"
            return "api_key_custom_stt_\(origin)"
        }
    }

    public static func apiKeyAccount(forLLM kind: LLMProviderKind, customBaseURL: String = "") -> String {
        switch kind {
        case .none, .managed: return ""
        case .groq: return "api_key_groq"
        case .openAI: return "api_key_openai"
        case .anthropic: return "api_key_anthropic"
        case .gemini: return "api_key_gemini"
        case .xAI: return "api_key_xai"
        case .ollama: return "api_key_ollama"
        case .customOpenAI:
            let effective = customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? kind.defaultBaseURL
                : customBaseURL
            let origin = EndpointValidator.originKey(for: effective) ?? "invalid"
            return "api_key_custom_llm_\(origin)"
        }
    }

    public static func makeSTT(
        settings: OrraSettings,
        secrets: SecretStoring,
        modelManager: LocalModelManager = LocalModelManager(),
        session: URLSession = .provider
    ) throws -> STTProvider {
        guard !settings.localOnly
                || settings.sttProvider.staysOnMac(model: settings.sttModel, endpoint: settings.sttCustomBaseURL) else {
            throw OrraError.blockedByLocalOnly(settings.sttProvider.displayName)
        }
        switch settings.sttProvider {
        case .appleSpeech:
            return AppleSpeechSTTProvider()
        case .parakeet:
            return try ManagedEngine(model: .parakeet, manager: modelManager)
        case .tinyasr:
            return try ManagedEngine(model: .tinyasr, manager: modelManager)
        case .localWhisper:
            let managed = ManagedModel.speech(id: settings.sttModel) ?? .whisper(.baseEn)
            let path = modelManager.engineURL(managed).path
            let helper = FileManager.default.fileExists(atPath: path) ? try modelManager.verifiedEngine(managed).path : nil
            return try LocalWhisperSTTProvider(modelURL: modelManager.location(managed), executablePath: helper)
        case .gemini:
            let keyAccount = apiKeyAccount(forSTT: .gemini)
            let key = secrets.readSecret(forKey: keyAccount) ?? ""
            guard !key.isEmpty else {
                throw OrraError.missingAPIKey(STTProviderKind.gemini.displayName)
            }
            let trimmedModel = settings.sttModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = trimmedModel.isEmpty ? STTProviderKind.gemini.defaultModel : trimmedModel
            return GeminiAudioSTTProvider(apiKey: key, model: model, session: session)
        case .groq, .openAI, .customOpenAI:
            let trimmedCustom = settings.sttCustomBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let baseURL = (settings.sttProvider == .customOpenAI && !trimmedCustom.isEmpty)
                ? trimmedCustom
                : settings.sttProvider.defaultBaseURL
            _ = try EndpointValidator.validatedBaseURL(baseURL)

            let keyAccount = apiKeyAccount(forSTT: settings.sttProvider, customBaseURL: baseURL)
            let key = secrets.readSecret(forKey: keyAccount) ?? ""
            if settings.sttProvider.requiresAPIKey && key.isEmpty {
                throw OrraError.missingAPIKey(settings.sttProvider.displayName)
            }

            let trimmedModel = settings.sttModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = trimmedModel.isEmpty ? settings.sttProvider.defaultModel : trimmedModel
            return OpenAICompatibleSTTProvider(baseURL: baseURL, apiKey: key, model: model, session: session)
        }
    }

    public static func makeLLM(
        settings: OrraSettings,
        secrets: SecretStoring,
        session: URLSession = .provider,
        modelManager: LocalModelManager = LocalModelManager()
    ) throws -> LLMProvider? {
        guard settings.llmProvider != .none else { return nil }
        // Same as cleanup being off: the transcript is still inserted, with offline formatting only.
        guard !settings.localOnly
                || settings.llmProvider.staysOnMac(model: settings.llmModel, endpoint: settings.llmCustomBaseURL) else { return nil }
        if settings.llmProvider == .managed {
            guard let model = ManagedModel.text(id: settings.llmModel) else {
                throw OrraError.localModelMissing(settings.llmModel)
            }
            return try ManagedEngine(model: model, manager: modelManager)
        }
        let trimmedCustom = settings.llmCustomBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = (settings.llmProvider == .customOpenAI && !trimmedCustom.isEmpty)
            ? trimmedCustom
            : settings.llmProvider.defaultBaseURL
        _ = try EndpointValidator.validatedBaseURL(baseURL)

        let keyAccount = apiKeyAccount(forLLM: settings.llmProvider, customBaseURL: baseURL)
        let key = secrets.readSecret(forKey: keyAccount) ?? ""
        if settings.llmProvider.requiresAPIKey && key.isEmpty {
            throw OrraError.missingAPIKey(settings.llmProvider.displayName)
        }

        let trimmedModel = settings.llmModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = trimmedModel.isEmpty ? settings.llmProvider.defaultModel : trimmedModel

        switch settings.llmProvider {
        case .none, .managed:
            return nil
        case .anthropic:
            return AnthropicLLMProvider(baseURL: baseURL, apiKey: key, model: model, session: session)
        case .gemini:
            return GeminiLLMProvider(baseURL: baseURL, apiKey: key, model: model, session: session)
        case .groq, .openAI, .xAI, .ollama, .customOpenAI:
            return OpenAICompatibleLLMProvider(baseURL: baseURL, apiKey: key, model: model, session: session)
        }
    }
}

extension ProviderFactory {
    /// The model that edits selected text: the chosen cloud, server or custom model, else the on-device Qwen
    /// that also serves Tab suggestions, so editing works with dictation cleanup off.
    public static func makeEditor(
        settings: OrraSettings,
        secrets: SecretStoring,
        modelManager: LocalModelManager = LocalModelManager()
    ) throws -> LLMProvider? {
        if settings.llmProvider != .managed || ManagedModel.text(id: settings.llmModel)?.isCustom == true
            || !modelManager.installed(.qwen35Base),
           let llm = try makeLLM(settings: settings, secrets: secrets, modelManager: modelManager) {
            return llm
        }
        return modelManager.installed(.qwen35Base) ? LocalEditor(manager: modelManager) : nil
    }
}

extension String {
    /// Reasoning models can put their thinking before the answer. Without its end there is no answer.
    func withoutThinking() throws -> String {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("<think>") else { return text }
        guard let end = text.range(of: "</think>") else { throw OrraError.incompleteResponse }
        return text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct DictationProcessor: Sendable {
    public init() {}

    public static let maxSelection = 12_000

    /// Used by voice commands and the edit menu. The result replaces the user's text, so it is all or nothing.
    public static func edit(
        instruction: String,
        selectedText: String?,
        appName: String?,
        llm: LLMProvider
    ) async throws -> String {
        try await edit(instruction: instruction, examples: [], selectedText: selectedText, appName: appName, llm: llm)
    }

    public static func edit(_ edit: TextEdit, selectedText: String, appName: String?, llm: LLMProvider) async throws -> String {
        try await self.edit(instruction: edit.instruction, examples: edit.examples, selectedText: selectedText, appName: appName, llm: llm)
    }

    private static func edit(
        instruction: String,
        examples: [(before: String, after: String)],
        selectedText: String?,
        appName: String?,
        llm: LLMProvider
    ) async throws -> String {
        let selected = selectedText ?? ""
        // The command-line engine stops at 2,048 tokens without saying so.
        guard selected.count <= maxSelection, !(llm is ManagedEngine) || selected.utf8.count <= 6_000 else {
            throw OrraError.selectionTooLong
        }
        func prompt(_ text: String) -> PromptPair {
            TextPipeline.buildCommandModePrompt(instruction: instruction, selectedText: text, activeAppName: appName)
        }
        var request = prompt(selected)
        request.examples = examples.map { .init(user: prompt($0.before).user, reply: $0.after) }
        let edited = try await llm.complete(prompt: request)
        guard selected.contains(where: { !$0.isWhitespace }) else { return edited }
        // Selecting a whole line often includes its line break. Keep it.
        let leading = selected.prefix(while: \.isWhitespace)
        let trailing = selected.reversed().prefix(while: \.isWhitespace).reversed()
        return leading + edited.trimmingCharacters(in: .whitespacesAndNewlines) + trailing
    }

    public func process(
        audio: AudioCaptureResult,
        settings: OrraSettings,
        stt: STTProvider,
        resolveLLM: @Sendable () throws -> LLMProvider?,
        resolveEditor: (@Sendable () throws -> LLMProvider?)? = nil,
        context: DictationContext = DictationContext(),
        onStage: (@Sendable (ProcessingStage) -> Void)? = nil
    ) async throws -> PipelineResult {
        onStage?(.transcribing)
        let hint = TextPipeline.buildSTTHintPrompt(dictionary: settings.dictionary)
        let rawTranscript = try await stt.transcribe(
            audio: audio,
            languages: settings.languages,
            hintPrompt: hint
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        try Task.checkCancellation()

        guard !rawTranscript.isEmpty else {
            return PipelineResult(
                rawTranscript: "",
                finalText: "",
                shouldPressEnter: false,
                wasCommandMode: false,
                durationSeconds: audio.durationSeconds
            )
        }

        let effectiveStyle = AppContextResolver.resolveStyle(
            defaultStyle: settings.style,
            appAwareEnabled: settings.appAwareStylesEnabled,
            customRules: settings.appStyleRules,
            bundleID: context.bundleID,
            appName: context.appName
        )

        // Raw style returns verbatim transcription without LLM rewrite or command interception.
        if effectiveStyle == .raw {
            return PipelineResult(
                rawTranscript: rawTranscript,
                finalText: rawTranscript,
                shouldPressEnter: false,
                wasCommandMode: false,
                durationSeconds: audio.durationSeconds
            )
        }

        // Defense-in-depth: never forward selectedText or screenContext for excluded apps.
        let isExcludedApp = AppContextResolver.isExcluded(
            bundleID: context.bundleID,
            userExcluded: settings.excludedBundleIDs
        )
        let safeSelectedText = isExcludedApp ? nil : context.selectedText
        let safeScreenContext = (settings.includeScreenContext && !isExcludedApp) ? context.screenContext : nil

        // Check Command Mode ("Hey Orra, ..." or direct edit command when text is selected)
        if let commandMatch = TextPipeline.detectCommandMode(
            transcript: rawTranscript,
            wakePhrase: settings.wakePhrase,
            hasSelectedText: !(safeSelectedText?.isEmpty ?? true)
        ) {
            let editor = if let resolveEditor { try resolveEditor() } else { try resolveLLM() }
            guard let llm = editor else {
                throw OrraError.commandModeRequiresLLM
            }
            onStage?(.polishing)
            let rewritten = try await Self.edit(
                instruction: commandMatch.instruction,
                selectedText: safeSelectedText,
                appName: context.appName,
                llm: llm
            )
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

        if !processed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let llm = try resolveLLM() {
            onStage?(.polishing)
            let prompt = TextPipeline.buildCleanupPrompt(
                transcript: processed,
                style: effectiveStyle,
                customStylePrompt: settings.customStylePrompt,
                dictionary: settings.dictionary,
                activeAppName: context.appName,
                screenContext: safeScreenContext
            )
            // A cut-off cleanup would lose words. Insert the transcript as spoken instead.
            do { processed = try await llm.complete(prompt: prompt) }
            catch OrraError.incompleteResponse {} catch OrraError.selectionTooLong {}
        }

        processed = TextPipeline.normalizeSpokenNumbers(processed)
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

/// Maps HTTP status codes to safe, redacted user-facing messages without echoing raw response bodies.
internal func safeHTTPStatusMessage(_ statusCode: Int) -> String {
    switch statusCode {
    case 300...399: return "The endpoint redirected — enter its final URL."
    case 400: return "Bad request — check your model name and settings."
    case 401, 403: return "Authentication failed — check your API key."
    case 404: return "Endpoint or model not found."
    case 413: return "Audio recording is too large for this provider."
    case 429: return "Rate limit exceeded — try again shortly."
    case 500...599: return "Provider service error — try again shortly."
    default: return "Request failed."
    }
}

private func validateHTTP(response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse else {
        throw OrraError.networkError("Invalid HTTP response.")
    }
    guard (200...299).contains(http.statusCode) else {
        throw OrraError.apiError(statusCode: http.statusCode, message: safeHTTPStatusMessage(http.statusCode))
    }
}
