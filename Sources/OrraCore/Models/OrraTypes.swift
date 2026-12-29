import Foundation

public enum TalkTriggerKey: String, CaseIterable, Codable, Sendable, Identifiable {
    case fnGlobe
    case rightOption
    case rightCommand

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fnGlobe: return "Fn / Globe"
        case .rightOption: return "Right Option (⌥)"
        case .rightCommand: return "Right Command (⌘)"
        }
    }

    public var shortName: String {
        switch self {
        case .fnGlobe: return "Fn"
        case .rightOption: return "Right ⌥"
        case .rightCommand: return "Right ⌘"
        }
    }
}

public enum DictationInsertionMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case allAtOnce
    case sentenceBySentence

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .allAtOnce: return "All at once"
        case .sentenceBySentence: return "Sentence by sentence"
        }
    }
}

public enum DictationStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case clean
    case email
    case chat
    case aiPrompt
    case notes
    case custom
    case raw

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .clean: return "Clean"
        case .email: return "Email"
        case .chat: return "Chat"
        case .aiPrompt: return "AI Prompt"
        case .notes: return "Notes"
        case .custom: return "Custom"
        case .raw: return "Raw"
        }
    }

    public var systemInstruction: String {
        switch self {
        case .clean:
            return "Light copy-edit only: remove fillers and fix grammar and punctuation while keeping every sentence and detail intact. Never summarize."
        case .email:
            return "Clean into polite email paragraphs keeping every date, amount, and request intact. Do not summarize or add a Subject line."
        case .chat:
            return "Clean into a natural, casual chat message keeping every question, point, and detail intact."
        case .aiPrompt:
            return "Clean into a clear prompt for an AI assistant, keeping every requirement, exact label, number, and file or symbol name verbatim."
        case .notes:
            return "Keep any opening sentence and format the spoken items as a bulleted list (`- ...`) without dropping any version, number, or detail."
        case .custom:
            return "Follow the user's custom style instructions carefully without omitting details."
        case .raw:
            return "Return the text verbatim without rewriting."
        }
    }
}

public enum STTProviderKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case appleSpeech
    case localWhisper
    case parakeet
    case tinyasr
    case groq
    case openAI
    case gemini
    case customOpenAI

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleSpeech: return "Apple Speech (On-Device)"
        case .parakeet: return "Parakeet (Offline)"
        case .tinyasr: return "TinyASR (Fast Offline)"
        case .localWhisper: return "Local Whisper (Offline)"
        case .groq: return "Groq Whisper"
        case .openAI: return "OpenAI"
        case .gemini: return "Google Gemini (Audio)"
        case .customOpenAI: return "Custom OpenAI-Compatible"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .appleSpeech, .localWhisper, .parakeet, .tinyasr: return ""
        case .groq: return "https://api.groq.com/openai/v1"
        case .openAI: return "https://api.openai.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .customOpenAI: return "http://localhost:8000/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .appleSpeech: return "on-device"
        case .parakeet: return ManagedModel.parakeet.id
        case .tinyasr: return ManagedModel.tinyasr.id
        case .localWhisper: return LocalWhisperModel.baseEn.rawValue
        case .groq: return "whisper-large-v3-turbo"
        case .openAI: return "gpt-4o-mini-transcribe"
        case .gemini: return "gemini-2.5-flash"
        case .customOpenAI: return "whisper-1"
        }
    }

    public var requiresAPIKey: Bool {
        switch self {
        case .appleSpeech, .localWhisper, .parakeet, .tinyasr, .customOpenAI: return false
        case .groq, .openAI, .gemini: return true
        }
    }

    public var isLocal: Bool {
        self == .appleSpeech || self == .localWhisper || self == .parakeet || self == .tinyasr
    }

    public func staysOnMac(model: String, endpoint: String) -> Bool {
        isLocal || self == .customOpenAI && EndpointValidator.staysOnMac(model: model, endpoint: endpoint, fallback: defaultBaseURL)
    }
}

public enum LocalWhisperModel: String, CaseIterable, Codable, Sendable, Identifiable {
    case tinyEn = "ggml-tiny.en.bin"
    case baseEn = "ggml-base.en.bin"
    case smallEn = "ggml-small.en.bin"
    case largeV3TurboQ5 = "ggml-large-v3-turbo-q5_0.bin"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tinyEn: return "Whisper Tiny (English, ~75 MB)"
        case .baseEn: return "Whisper Base (English, ~142 MB)"
        case .smallEn: return "Whisper Small (English, ~466 MB)"
        case .largeV3TurboQ5: return "Whisper Large v3 Turbo Q5 (Multilingual, ~547 MB)"
        }
    }

}

public enum LLMProviderKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case none
    case groq
    case openAI
    case anthropic
    case gemini
    case xAI
    case ollama
    case managed
    case customOpenAI

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "Off (Local Cleanup Only)"
        case .groq: return "Groq"
        case .openAI: return "OpenAI (GPT)"
        case .anthropic: return "Anthropic (Claude)"
        case .gemini: return "Google (Gemini)"
        case .xAI: return "xAI (Grok)"
        case .managed: return "Orra Local Models"
        case .ollama: return "Ollama (Local)"
        case .customOpenAI: return "Custom OpenAI-Compatible"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .none: return ""
        case .groq: return "https://api.groq.com/openai/v1"
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .xAI: return "https://api.x.ai/v1"
        case .managed: return ""
        case .ollama: return "http://localhost:11434/v1"
        case .customOpenAI: return "http://localhost:1234/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .none: return ""
        case .groq: return "llama-3.3-70b-versatile"
        case .openAI: return "gpt-4o-mini"
        case .anthropic: return "claude-3-5-haiku-latest"
        case .gemini: return "gemini-2.5-flash"
        case .xAI: return "grok-3-mini"
        case .managed: return ManagedModel.gemma.id
        case .ollama: return "llama3.2"
        case .customOpenAI: return "local-model"
        }
    }

    public var requiresAPIKey: Bool {
        switch self {
        case .none, .managed, .ollama, .customOpenAI: return false
        default: return true
        }
    }

    public func staysOnMac(model: String, endpoint: String) -> Bool {
        switch self {
        case .none, .managed: return true
        case .ollama: return EndpointValidator.staysOnMac(model: model, endpoint: "", fallback: defaultBaseURL)
        case .customOpenAI: return EndpointValidator.staysOnMac(model: model, endpoint: endpoint, fallback: defaultBaseURL)
        case .groq, .openAI, .anthropic, .gemini, .xAI: return false
        }
    }
}

public struct DictionaryEntry: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var spoken: String
    public var replacement: String

    public init(id: UUID = UUID(), spoken: String, replacement: String) {
        self.id = id
        self.spoken = spoken
        self.replacement = replacement
    }
}

public struct SnippetEntry: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var trigger: String
    public var expansion: String

    public init(id: UUID = UUID(), trigger: String, expansion: String) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
    }
}

public struct HistoryEntry: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var timestamp: Date
    public var rawText: String
    public var finalText: String
    public var style: DictationStyle
    public var durationSeconds: Double
    public var wasCommandMode: Bool
    /// Recorded while history was off: listed until Orra quits, never encoded or written to disk.
    public var sessionOnly = false

    private enum CodingKeys: String, CodingKey {
        case id, timestamp, rawText, finalText, style, durationSeconds, wasCommandMode
    }

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        rawText: String,
        finalText: String,
        style: DictationStyle,
        durationSeconds: Double,
        wasCommandMode: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.rawText = rawText
        self.finalText = finalText
        self.style = style
        self.durationSeconds = durationSeconds
        self.wasCommandMode = wasCommandMode
    }

    public var wordCount: Int {
        finalText.split { $0.isWhitespace || $0.isNewline }.count
    }
}

public struct OrraSettings: Codable, Sendable, Equatable {
    public var dictationEnabled: Bool
    public var triggerKey: TalkTriggerKey
    public var sttProvider: STTProviderKind
    public var sttModel: String
    public var sttCustomBaseURL: String

    public var llmProvider: LLMProviderKind
    public var llmModel: String
    public var llmCustomBaseURL: String
    /// Keeps the three values above equal to autocomplete's, so one loaded model serves both.
    public var cleanupUsesAutocompleteModel = false

    public var style: DictationStyle
    public var insertionMode: DictationInsertionMode
    public var customStylePrompt: String
    public var languages: [String] // Empty means detect automatically
    public var wakePhrase: String
    public var preserveClipboard: Bool
    public var preferredMicUID: String // "" means system default
    public var avoidBluetoothHFP: Bool
    public var autoDuckAudio: Bool
    public var appAwareStylesEnabled: Bool
    public var includeScreenContext: Bool
    public var saveHistory = true
    /// Blocks every provider that would send audio or text off this Mac. Enforced in ProviderFactory.
    public var localOnly = false
    public var paused = false
    /// Nil while paused means until the user resumes.
    public var pausedUntil: Date?
    /// Bundle ID to the end of its pause.
    public var appPauses: [String: Date] = [:]
    public var editEnabled = true
    public var customModels: [CustomModel] = []
    public var appStyleRules: [AppStyleRule]
    public var excludedBundleIDs: [String]
    public var autocomplete: AutocompleteSettings
    public var autocorrect: AutocorrectSettings

    public var dictionary: [DictionaryEntry]
    public var snippets: [SnippetEntry]

    public init(
        dictationEnabled: Bool = true,
        triggerKey: TalkTriggerKey = .fnGlobe,
        sttProvider: STTProviderKind = .appleSpeech,
        sttModel: String? = nil,
        sttCustomBaseURL: String = "",
        llmProvider: LLMProviderKind = .none,
        llmModel: String? = nil,
        llmCustomBaseURL: String = "",
        style: DictationStyle = .clean,
        insertionMode: DictationInsertionMode = .allAtOnce,
        customStylePrompt: String = "",
        languages: [String] = [],
        wakePhrase: String = "Hey Orra",
        preserveClipboard: Bool = true,
        preferredMicUID: String = "",
        avoidBluetoothHFP: Bool = true,
        autoDuckAudio: Bool = false,
        appAwareStylesEnabled: Bool = true,
        includeScreenContext: Bool = false,
        appStyleRules: [AppStyleRule] = [],
        excludedBundleIDs: [String] = [],
        autocomplete: AutocompleteSettings = AutocompleteSettings(),
        autocorrect: AutocorrectSettings = AutocorrectSettings(),
        dictionary: [DictionaryEntry] = [],
        snippets: [SnippetEntry] = []
    ) {
        self.dictationEnabled = dictationEnabled
        self.triggerKey = triggerKey
        self.sttProvider = sttProvider
        self.sttModel = sttModel ?? sttProvider.defaultModel
        self.sttCustomBaseURL = sttCustomBaseURL
        self.llmProvider = llmProvider
        self.llmModel = llmModel ?? llmProvider.defaultModel
        self.llmCustomBaseURL = llmCustomBaseURL
        self.style = style
        self.insertionMode = insertionMode
        self.customStylePrompt = customStylePrompt
        self.languages = languages
        self.wakePhrase = wakePhrase
        self.preserveClipboard = preserveClipboard
        self.preferredMicUID = preferredMicUID
        self.avoidBluetoothHFP = avoidBluetoothHFP
        self.autoDuckAudio = autoDuckAudio
        self.appAwareStylesEnabled = appAwareStylesEnabled
        self.includeScreenContext = includeScreenContext
        self.appStyleRules = appStyleRules
        self.excludedBundleIDs = excludedBundleIDs
        self.autocomplete = autocomplete
        self.autocorrect = autocorrect
        self.dictionary = dictionary
        self.snippets = snippets
    }

    /// Call after any change to the models, before saving.
    public mutating func syncCleanupModel() {
        guard cleanupUsesAutocompleteModel else { return }
        llmProvider = autocomplete.provider
        llmModel = autocomplete.model
        llmCustomBaseURL = autocomplete.customBaseURL
    }

    private enum CodingKeys: String, CodingKey {
        case dictationEnabled, triggerKey, sttProvider, sttModel, sttCustomBaseURL
        case llmProvider, llmModel, llmCustomBaseURL, cleanupUsesAutocompleteModel
        case style, insertionMode, customStylePrompt, languages, wakePhrase
        case preserveClipboard, preferredMicUID
        case avoidBluetoothHFP, autoDuckAudio
        case appAwareStylesEnabled, includeScreenContext, saveHistory, localOnly, paused, pausedUntil, appPauses, editEnabled
        case appStyleRules, excludedBundleIDs, autocomplete, autocorrect
        case dictionary, snippets, customModels
    }

    /// Before multi-select this was one text field, where some people typed "en, es".
    private enum OldKeys: String, CodingKey { case language }

    /// Forward-compatible decoder: missing keys or unknown enum values fall back to safe defaults
    /// rather than wiping the user's settings, dictionary, and snippets across app upgrades.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = OrraSettings()

        self.dictationEnabled = try c.decodeIfPresent(Bool.self, forKey: .dictationEnabled) ?? defaults.dictationEnabled

        let rawTrigger = try c.decodeIfPresent(String.self, forKey: .triggerKey)
        self.triggerKey = rawTrigger.flatMap(TalkTriggerKey.init(rawValue:)) ?? defaults.triggerKey

        let rawSTT = try c.decodeIfPresent(String.self, forKey: .sttProvider)
        self.sttProvider = rawSTT.flatMap(STTProviderKind.init(rawValue:)) ?? defaults.sttProvider
        self.sttModel = try c.decodeIfPresent(String.self, forKey: .sttModel) ?? self.sttProvider.defaultModel
        self.sttCustomBaseURL = try c.decodeIfPresent(String.self, forKey: .sttCustomBaseURL) ?? defaults.sttCustomBaseURL

        let rawLLM = try c.decodeIfPresent(String.self, forKey: .llmProvider)
        self.llmProvider = rawLLM.flatMap(LLMProviderKind.init(rawValue:)) ?? defaults.llmProvider
        self.llmModel = try c.decodeIfPresent(String.self, forKey: .llmModel) ?? self.llmProvider.defaultModel
        self.llmCustomBaseURL = try c.decodeIfPresent(String.self, forKey: .llmCustomBaseURL) ?? defaults.llmCustomBaseURL
        self.cleanupUsesAutocompleteModel = try c.decodeIfPresent(Bool.self, forKey: .cleanupUsesAutocompleteModel) ?? false

        let rawStyle = try c.decodeIfPresent(String.self, forKey: .style)
        self.style = rawStyle.flatMap(DictationStyle.init(rawValue:)) ?? defaults.style
        let rawInsertion = try c.decodeIfPresent(String.self, forKey: .insertionMode)
        self.insertionMode = rawInsertion.flatMap(DictationInsertionMode.init(rawValue:)) ?? defaults.insertionMode
        self.customStylePrompt = try c.decodeIfPresent(String.self, forKey: .customStylePrompt) ?? defaults.customStylePrompt
        let oldLanguage = try decoder.container(keyedBy: OldKeys.self).decodeIfPresent(String.self, forKey: .language) ?? ""
        self.languages = SpeechLanguage.valid(try c.decodeIfPresent([String].self, forKey: .languages)
                                              ?? oldLanguage.components(separatedBy: ","))
        self.customModels = try c.decodeIfPresent([CustomModel].self, forKey: .customModels) ?? []
        self.wakePhrase = try c.decodeIfPresent(String.self, forKey: .wakePhrase) ?? defaults.wakePhrase
        self.preserveClipboard = try c.decodeIfPresent(Bool.self, forKey: .preserveClipboard) ?? defaults.preserveClipboard
        self.preferredMicUID = try c.decodeIfPresent(String.self, forKey: .preferredMicUID) ?? defaults.preferredMicUID
        self.avoidBluetoothHFP = try c.decodeIfPresent(Bool.self, forKey: .avoidBluetoothHFP) ?? defaults.avoidBluetoothHFP
        self.autoDuckAudio = try c.decodeIfPresent(Bool.self, forKey: .autoDuckAudio) ?? defaults.autoDuckAudio
        self.appAwareStylesEnabled = try c.decodeIfPresent(Bool.self, forKey: .appAwareStylesEnabled) ?? defaults.appAwareStylesEnabled
        self.includeScreenContext = try c.decodeIfPresent(Bool.self, forKey: .includeScreenContext) ?? defaults.includeScreenContext
        self.saveHistory = try c.decodeIfPresent(Bool.self, forKey: .saveHistory) ?? defaults.saveHistory
        self.localOnly = try c.decodeIfPresent(Bool.self, forKey: .localOnly) ?? defaults.localOnly
        self.paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? defaults.paused
        self.pausedUntil = try c.decodeIfPresent(Date.self, forKey: .pausedUntil)
        self.appPauses = try c.decodeIfPresent([String: Date].self, forKey: .appPauses) ?? [:]
        self.editEnabled = try c.decodeIfPresent(Bool.self, forKey: .editEnabled) ?? defaults.editEnabled
        self.appStyleRules = try c.decodeIfPresent([AppStyleRule].self, forKey: .appStyleRules) ?? defaults.appStyleRules
        self.excludedBundleIDs = try c.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? defaults.excludedBundleIDs
        self.autocomplete = try c.decodeIfPresent(AutocompleteSettings.self, forKey: .autocomplete) ?? defaults.autocomplete
        self.autocorrect = try c.decodeIfPresent(AutocorrectSettings.self, forKey: .autocorrect) ?? defaults.autocorrect
        self.dictionary = try c.decodeIfPresent([DictionaryEntry].self, forKey: .dictionary) ?? defaults.dictionary
        self.snippets = try c.decodeIfPresent([SnippetEntry].self, forKey: .snippets) ?? defaults.snippets
    }
}

public struct AudioCaptureResult: Sendable {
    public let samples: [Int16]
    public let sampleRate: UInt32
    public let durationSeconds: Double

    public init(samples: [Int16], sampleRate: UInt32 = 16_000, durationSeconds: Double? = nil) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.durationSeconds = durationSeconds ?? (sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0)
    }

    /// Lazily encodes 16 kHz mono WAV only for cloud STT adapters; local STT (M2) consumes `samples` directly.
    public var wavData: Data {
        WAVEncoder.encode(samples: samples, sampleRate: sampleRate, channels: 1)
    }
}

public enum ProcessingStage: Sendable, Equatable {
    case transcribing
    case polishing
}

public struct PipelineResult: Sendable, Equatable {
    public let rawTranscript: String
    public let finalText: String
    public let shouldPressEnter: Bool
    public let wasCommandMode: Bool
    public let durationSeconds: Double

    public init(
        rawTranscript: String,
        finalText: String,
        shouldPressEnter: Bool,
        wasCommandMode: Bool,
        durationSeconds: Double
    ) {
        self.rawTranscript = rawTranscript
        self.finalText = finalText
        self.shouldPressEnter = shouldPressEnter
        self.wasCommandMode = wasCommandMode
        self.durationSeconds = durationSeconds
    }
}

public enum OrraError: Error, LocalizedError, Sendable, Equatable {
    case missingAPIKey(String)
    case blockedByLocalOnly(String)
    case invalidEndpoint(String)
    case networkError(String)
    case apiError(statusCode: Int, message: String)
    case audioCaptureFailed(String)
    case emptyAudio
    case commandModeRequiresLLM
    case selectionTooLong
    case incompleteResponse
    case localModelMissing(String)
    case unsupportedModelFile(String)
    case localRuntimeMissing(String)
    case speechPermissionDenied
    case onDeviceSpeechUnavailable(String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            return "Missing API key for \(provider). Add it in Providers & Mic."
        case .blockedByLocalOnly(let provider):
            return "Local Only is on, so \(provider) is blocked. Choose an on-device model in Providers & Mic."
        case .invalidEndpoint(let reason):
            return "Invalid API endpoint: \(reason)"
        case .networkError(let message):
            return "Network error: \(message)"
        case .apiError(let code, let message):
            return "Provider error (\(code)): \(message)"
        case .audioCaptureFailed(let message):
            return "Audio capture failed: \(message)"
        case .emptyAudio:
            return "No audio captured."
        case .commandModeRequiresLLM:
            return "To edit text, install Qwen 3.5 2B in Local Models or choose a cleanup provider in Providers & Mic."
        case .selectionTooLong:
            return "Too much text to edit at once. Select less and try again."
        case .incompleteResponse:
            return "The model stopped before finishing, so nothing was changed."
        case .unsupportedModelFile(let file):
            return "\(file) can’t be used. Choose a GGUF text model or a whisper.cpp speech model."
        case .localModelMissing(let model):
            return "Local model \(model) is not downloaded yet. Install it in Local Models."
        case .localRuntimeMissing(let hint):
            return "Local engine error. \(hint)"
        case .speechPermissionDenied:
            return "Speech Recognition permission is required for Apple Speech."
        case .onDeviceSpeechUnavailable(let locale):
            return "On-device Apple Speech is unavailable for \(locale). Download the dictation language in System Settings › Keyboard › Dictation, or switch to Local Whisper."
        case .decodingError(let message):
            return "Failed to parse API response: \(message)"
        }
    }
}
