import Foundation

/// Transcribes audio directly via Google Gemini's multimodal `generateContent` endpoint
/// using inline base64 WAV data, `systemInstruction` separation, and `x-goog-api-key`.
public struct GeminiAudioSTTProvider: STTProvider {
    /// Conservative cap below Gemini's 20 MB inline payload limit (accounting for base64 expansion).
    public static let maxInlineWAVBytes = 14 * 1024 * 1024

    public let baseURL: String
    public let apiKey: String
    public let model: String
    private let session: URLSession

    public init(
        baseURL: String = STTProviderKind.gemini.defaultBaseURL,
        apiKey: String,
        model: String = STTProviderKind.gemini.defaultModel,
        session: URLSession = .provider
    ) {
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
        guard EndpointValidator.isValidGeminiModelID(model) else {
            throw OrraError.invalidEndpoint("Invalid Gemini model identifier.")
        }

        let wav = audio.wavData
        guard wav.count <= Self.maxInlineWAVBytes else {
            throw OrraError.apiError(statusCode: 413, message: safeHTTPStatusMessage(413))
        }

        let url = base.appendingPathComponent("models/\(model):generateContent")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        var systemText = "You are a speech-to-text transcription engine. Transcribe the spoken audio verbatim. Output ONLY the transcript text with no preamble or commentary."
        if !languages.isEmpty {
            systemText += " Expected language: \(languages.map { Locale(identifier: "en").localizedString(forIdentifier: $0) ?? $0 }.joined(separator: " or "))."
        }
        if let hintPrompt = hintPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !hintPrompt.isEmpty {
            systemText += " Preferred vocabulary spellings: \(hintPrompt)."
        }

        struct InlineData: Encodable {
            let mimeType: String
            let data: String
        }
        struct Part: Encodable {
            let text: String?
            let inlineData: InlineData?
        }
        struct Content: Encodable { let parts: [Part] }
        struct GenerationConfig: Encodable { let temperature: Double }
        struct GeminiAudioRequest: Encodable {
            let systemInstruction: Content
            let contents: [Content]
            let generationConfig: GenerationConfig
        }

        let payload = GeminiAudioRequest(
            systemInstruction: .init(parts: [.init(text: systemText, inlineData: nil)]),
            contents: [
                .init(parts: [
                    .init(text: nil, inlineData: .init(mimeType: "audio/wav", data: wav.base64EncodedString()))
                ])
            ],
            generationConfig: .init(temperature: 0.0)
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OrraError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OrraError.networkError("Invalid HTTP response.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw OrraError.apiError(statusCode: http.statusCode, message: safeHTTPStatusMessage(http.statusCode))
        }

        struct GeminiResponse: Decodable {
            struct PromptFeedback: Decodable { let blockReason: String? }
            struct Candidate: Decodable {
                struct Content: Decodable {
                    struct Part: Decodable { let text: String? }
                    let parts: [Part]?
                }
                let content: Content?
                let finishReason: String?
            }
            let promptFeedback: PromptFeedback?
            let candidates: [Candidate]?
        }

        do {
            let decoded = try JSONDecoder().decode(GeminiResponse.self, from: data)
            if let blockReason = decoded.promptFeedback?.blockReason, !blockReason.isEmpty {
                throw OrraError.decodingError("Gemini blocked the audio request (\(blockReason)).")
            }
            guard let firstCandidate = decoded.candidates?.first else {
                throw OrraError.decodingError("Gemini returned no transcription candidates.")
            }
            return (firstCandidate.content?.parts?.compactMap(\.text).joined() ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let err as OrraError {
            throw err
        } catch {
            throw OrraError.decodingError("Unexpected Gemini audio payload.")
        }
    }
}
