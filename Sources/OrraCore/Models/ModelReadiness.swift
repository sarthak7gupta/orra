import Foundation

/// The inputs that can change which model actually runs. Identical text models share a check.
public enum ModelProbe: Hashable, Sendable {
    case speech(STTProviderKind, String, String, [String])
    case text(LLMProviderKind, String, String)

    public var needsConsent: Bool {
        switch self {
        case let .speech(provider, _, _, _): !provider.isLocal
        case let .text(provider, _, _): provider != .managed && provider != .none
        }
    }

    public var staysOnMac: Bool {
        switch self {
        case let .speech(provider, model, endpoint, _): provider.staysOnMac(model: model, endpoint: endpoint)
        case let .text(provider, model, endpoint): provider.staysOnMac(model: model, endpoint: endpoint)
        }
    }

    public var managed: ManagedModel? {
        switch self {
        case let .speech(.localWhisper, id, _, _): ManagedModel.speech(id: id)
        case let .speech(.parakeet, id, _, _): id == ManagedModel.parakeet.id ? .parakeet : nil
        case let .speech(.tinyasr, id, _, _): id == ManagedModel.tinyasr.id ? .tinyasr : nil
        case let .text(.managed, id, _): ManagedModel.text(id: id)
        default: nil
        }
    }

    public func configurationIssue(available: Set<ManagedModel>, secrets: SecretStoring) -> String? {
        let id: String
        let needsInstall: Bool
        let account: String?
        switch self {
        case .speech(.appleSpeech, _, _, _): return nil
        case let .speech(provider, model, _, _):
            id = model
            needsInstall = provider.isLocal
            account = provider.requiresAPIKey ? ProviderFactory.apiKeyAccount(forSTT: provider) : nil
        case let .text(provider, model, _):
            guard provider != .none else { return "Select a provider." }
            id = model
            needsInstall = provider == .managed
            account = provider.requiresAPIKey ? ProviderFactory.apiKeyAccount(forLLM: provider) : nil
        }
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "Select a model." }
        if needsInstall {
            guard let managed else { return "Select a valid local model." }
            if managed.isCustom, !available.contains(managed) { return "\(managed.title) or its engine is missing. Check Local Models." }
            if !available.contains(managed) { return "Install \(managed.title) and its engine in Local Models." }
        }
        if let account, (secrets.readSecret(forKey: account) ?? "").isEmpty { return "Add an API key." }
        return nil
    }

    /// Use the production inference path with synthetic input only. Never use a microphone or user text.
    public func run(localOnly: Bool, secrets: SecretStoring, manager: LocalModelManager, session: URLSession = .provider) async throws {
        try Task.checkCancellation()
        switch self {
        case let .speech(provider, model, endpoint, languages):
            var settings = OrraSettings(sttProvider: provider, sttModel: model, sttCustomBaseURL: endpoint)
            settings.localOnly = localOnly
            let stt = try ProviderFactory.makeSTT(settings: settings, secrets: secrets, modelManager: manager, session: session)
            let silence = AudioCaptureResult(samples: Array(repeating: 0, count: 16_000))
            _ = try await stt.transcribe(audio: silence, languages: languages, hintPrompt: nil)
        case let .text(provider, model, endpoint):
            var settings = OrraSettings(llmProvider: provider, llmModel: model, llmCustomBaseURL: endpoint)
            settings.localOnly = localOnly
            guard let llm = try ProviderFactory.makeLLM(settings: settings, secrets: secrets, session: session, modelManager: manager) else {
                throw OrraError.localModelMissing(model)
            }
            // Also warms the real local completion runtime before the first keystroke.
            let prompt = managed == .qwen35Base
                ? AutocompleteEngine.buildPrompt(prefix: "Thank you for your ", suffix: "", appName: nil, style: .clean, predictionLength: .short)
                : PromptPair(system: "Answer in one word.", user: "Reply with OK.")
            let reply = try await llm.complete(prompt: prompt)
            guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw OrraError.decodingError("The model returned no text.")
            }
        }
    }
}

extension OrraSettings {
    public var requiredModels: [ModelProbe: String] {
        var result: [ModelProbe: String] = [:]
        if dictationEnabled {
            result[.speech(sttProvider, sttModel, sttCustomBaseURL, languages)] = "Speech"
            if llmProvider != .none {
                result[.text(llmProvider, llmModel, llmCustomBaseURL)] = "Cleanup and commands"
            }
        }
        if autocomplete.enabled {
            let check = ModelProbe.text(autocomplete.provider, autocomplete.model, autocomplete.customBaseURL)
            result[check] = result[check] == nil ? "Autocomplete" : "Cleanup, commands and autocomplete"
        }
        return result
    }
}

extension LocalModelManager {
    /// A replaced model or engine invalidates the previous load test, even at the same path.
    public func installationDates(_ model: ManagedModel) -> [Date]? {
        guard installed(model), hasEngine(model) else { return nil }
        let urls = model.files.map { file($0, for: model) } + model.engines.map { engineURL(named: $0) }
        return try? urls.map { url in
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .attributeModificationDateKey])
            return max(values.contentModificationDate ?? .distantPast, values.attributeModificationDate ?? .distantPast)
        }
    }
}
