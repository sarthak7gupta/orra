import Foundation

/// Transcribes audio directly via Google Gemini's multimodal `generateContent` endpoint
/// using inline base64 WAV data and `x-goog-api-key`.
public struct GeminiAudioSTTProvider: STTProvider {
    public let baseURL: String
    public let apiKey: String
    public let model: String
    private let session: URLSession

    public init(
        baseURL: String = STTProviderKind.gemini.defaultBaseURL,
        apiKey: String,
        model: String = STTProviderKind.gemini.defaultModel,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    public func transcribe(
        audio: AudioCaptureResult,
        language: String?,
        hintPrompt: String?
    ) async throws -> String {
        let base = try EndpointValidator.validatedBaseURL(baseURL)
        let allowedModelChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        guard !model.isEmpty,
              model.unicodeScalars.allSatisfy({ allowedModelChars.contains($0) }) else {
            throw OrraError.invalidEndpoint("Invalid Gemini model identifier.")
        }

        let url = base.appendingPathComponent("models/\(model):generateContent")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        var instruction = "Transcribe the spoken audio verbatim. Output ONLY the transcript text with no preamble or commentary."
        if let language = language?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty {
            instruction += " Spoken language: \(language)."
        }
        if let hintPrompt = hintPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !hintPrompt.isEmpty {
            instruction += " Preferred vocabulary/spellings: \(hintPrompt)."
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
            let contents: [Content]
            let generationConfig: GenerationConfig
        }

        let payload = GeminiAudioRequest(
            contents: [
                .init(parts: [
                    .init(text: instruction, inlineData: nil),
                    .init(text: nil, inlineData: .init(mimeType: "audio/wav", data: audio.wavData.base64EncodedString()))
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
            return (decoded.candidates?.first?.content?.parts?.compactMap(\.text).joined() ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            throw OrraError.decodingError("Unexpected Gemini audio payload.")
        }
    }
}
