import Foundation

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
            return "Clean up grammar, punctuation, and filler words while keeping the speaker's natural voice and meaning intact."
        case .email:
            return "Format as a clear, concise, polite email with natural paragraph breaks."
        case .chat:
            return "Format as a casual, concise chat message. Keep it natural and avoid overly formal punctuation."
        case .aiPrompt:
            return "Rewrite into a crisp, structured, zero-fluff prompt for an AI assistant. Resolve all self-corrections and use concise bullet points when multiple requirements are listed."
        case .notes:
            return "Format as clean, scannable bullet-point notes capturing every key detail."
        case .custom:
            return "Follow the user's custom style instructions carefully."
        case .raw:
            return "Return the text verbatim without rewriting."
        }
    }
}

public enum STTProviderKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case groq
    case openAI
    case customOpenAI

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .groq: return "Groq Whisper"
        case .openAI: return "OpenAI"
        case .customOpenAI: return "Custom OpenAI-Compatible"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .groq: return "https://api.groq.com/openai/v1"
        case .openAI: return "https://api.openai.com/v1"
        case .customOpenAI: return "http://localhost:8000/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .groq: return "whisper-large-v3-turbo"
        case .openAI: return "gpt-4o-mini-transcribe"
        case .customOpenAI: return "whisper-1"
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
        case .ollama: return "llama3.2"
        case .customOpenAI: return "local-model"
        }
    }

    public var requiresAPIKey: Bool {
        switch self {
        case .none, .ollama: return false
        default: return true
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
    public var sttProvider: STTProviderKind
    public var sttModel: String
    public var sttCustomBaseURL: String

    public var llmProvider: LLMProviderKind
    public var llmModel: String
    public var llmCustomBaseURL: String

    public var style: DictationStyle
    public var customStylePrompt: String
    public var language: String // "" means auto-detect
    public var wakePhrase: String
    public var preserveClipboard: Bool
    public var preferredMicUID: String // "" means system default

    public var dictionary: [DictionaryEntry]
    public var snippets: [SnippetEntry]

    public init(
        sttProvider: STTProviderKind = .groq,
        sttModel: String = STTProviderKind.groq.defaultModel,
        sttCustomBaseURL: String = "",
        llmProvider: LLMProviderKind = .groq,
        llmModel: String = LLMProviderKind.groq.defaultModel,
        llmCustomBaseURL: String = "",
        style: DictationStyle = .clean,
        customStylePrompt: String = "",
        language: String = "",
        wakePhrase: String = "Hey Orra",
        preserveClipboard: Bool = true,
        preferredMicUID: String = "",
        dictionary: [DictionaryEntry] = [],
        snippets: [SnippetEntry] = []
    ) {
        self.sttProvider = sttProvider
        self.sttModel = sttModel
        self.sttCustomBaseURL = sttCustomBaseURL
        self.llmProvider = llmProvider
        self.llmModel = llmModel
        self.llmCustomBaseURL = llmCustomBaseURL
        self.style = style
        self.customStylePrompt = customStylePrompt
        self.language = language
        self.wakePhrase = wakePhrase
        self.preserveClipboard = preserveClipboard
        self.preferredMicUID = preferredMicUID
        self.dictionary = dictionary
        self.snippets = snippets
    }
}

public struct AudioCaptureResult: Sendable {
    public let wavData: Data
    public let durationSeconds: Double

    public init(wavData: Data, durationSeconds: Double) {
        self.wavData = wavData
        self.durationSeconds = durationSeconds
    }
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

public enum OrraError: Error, LocalizedError, Sendable {
    case missingAPIKey(String)
    case invalidEndpoint(String)
    case networkError(String)
    case apiError(statusCode: Int, message: String)
    case audioCaptureFailed(String)
    case emptyAudio
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            return "Missing API key for \(provider). Add it in Orra Settings."
        case .invalidEndpoint(let url):
            return "Invalid API endpoint: \(url)"
        case .networkError(let message):
            return "Network error: \(message)"
        case .apiError(let code, let message):
            return "API error (\(code)): \(message)"
        case .audioCaptureFailed(let message):
            return "Audio capture failed: \(message)"
        case .emptyAudio:
            return "No audio captured."
        case .decodingError(let message):
            return "Failed to parse API response: \(message)"
        }
    }
}
