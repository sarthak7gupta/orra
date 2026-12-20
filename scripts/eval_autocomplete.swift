import Foundation
import OrraCore

/// Runs synthetic inputs only, with the production provider and Mac spelling guard.
@main
struct Evaluate {
    struct Sample: Decodable {
        let id: String
        let prefix: String
        let suffix: String?
        let app: String?
        let title: String?
        let conversation: String?
        let style: String?
    }

    struct Result: Encodable {
        let id: String
        let suggestion: String?
        let ms: Int
    }

    @MainActor
    static func main() async throws {
        let rows = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let settings = AutocompleteSettings(enabled: true, provider: .managed, model: ManagedModel.qwen35Base.id)
        guard let provider = try AutocompleteEngine.makeProvider(settings: settings, secrets: KeychainStore()) else {
            throw OrraError.localRuntimeMissing("Install Qwen 3.5 2B Base first.")
        }
        defer { LlamaServerClient.shutdownSync() }
        for row in rows {
            let start = ProcessInfo.processInfo.systemUptime
            let suffix = row.suffix ?? ""
            var result: String?
            if AutocompleteEngine.canComplete(prefix: row.prefix, suffix: suffix) {
                let prompt = AutocompleteEngine.buildPrompt(
                    prefix: row.prefix, suffix: suffix, appName: row.app ?? "Drafts",
                    windowTitle: row.title ?? "Untitled", style: DictationStyle(rawValue: row.style ?? "") ?? .clean,
                    localBaseModel: settings.usesLocalBaseModel, conversation: row.conversation
                )
                do {
                    let raw = try await provider.complete(prompt: prompt)
                    if let clean = AutocompleteEngine.sanitizeSuggestion(raw, prefix: row.prefix) {
                        result = WordCompletion.finish(clean, prefix: row.prefix, suffix: suffix, localBaseModel: settings.usesLocalBaseModel)
                    }
                } catch OrraError.decodingError {
                    // A model can stop before producing any visible continuation.
                }
            }
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let data = try JSONEncoder().encode(Result(id: row.id, suggestion: result, ms: ms))
            print(String(decoding: data, as: UTF8.self))
        }
    }
}
