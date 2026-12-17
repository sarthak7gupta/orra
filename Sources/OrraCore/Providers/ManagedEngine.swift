import Foundation

/// Only run the helper pinned by this app build.
struct ManagedEngine: STTProvider, LLMProvider {
    let model: ManagedModel
    let directory: URL
    let manager: LocalModelManager

    init(model: ManagedModel, manager: LocalModelManager) throws {
        guard manager.installed(model) else { throw OrraError.localModelMissing(model.title) }
        self.model = model
        self.directory = manager.location(model)
        self.manager = manager
    }

    func transcribe(audio: AudioCaptureResult, language: String?, hintPrompt: String?) async throws -> String {
        guard model == .parakeet else { throw OrraError.localModelMissing("Parakeet") }
        let wav = try Self.temporaryFile(audio.wavData, extension: "wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        let args = ["--tokens=\(directory.path)/tokens.txt", "--model-type=nemo_transducer",
                    "--encoder=\(directory.path)/encoder.int8.onnx", "--decoder=\(directory.path)/decoder.int8.onnx",
                    "--joiner=\(directory.path)/joiner.int8.onnx", "--num-threads=4", wav.path]
        let json = try await runLocalEngine(manager.verifiedEngine(model).path, args, timeout: 120)
        struct Result: Decodable { let text: String }
        return try JSONDecoder().decode(Result.self, from: Data(json.utf8)).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func complete(prompt: PromptPair) async throws -> String {
        guard ManagedModel.text.contains(model) else { throw OrraError.localModelMissing("Text model") }
        // Keep the prompt out of process arguments. Gemma folds the system turn into the user turn.
        let input = try Self.temporaryFile(Data(prompt.user.utf8), extension: "txt")
        defer { try? FileManager.default.removeItem(at: input) }
        let system = try Self.temporaryFile(Data(prompt.system.utf8), extension: "txt")
        defer { try? FileManager.default.removeItem(at: system) }
        let maxOut = prompt.maxTokens ?? 2048
        let ctxSize = prompt.maxTokens != nil ? "2048" : "8192"
        let args = ["-m", directory.appendingPathComponent(model.files[0]).path,
                    "-cnv", "--single-turn", "--no-display-prompt", "--no-warmup", "--simple-io", "--no-escape",
                    "--system-prompt-file", system.path, "-f", input.path,
                    "-c", ctxSize, "-n", String(maxOut), "--temp", "0.1"]
        var text = try await runLocalEngine(manager.verifiedEngine(model).path, args, timeout: 120)
        let marker = " [end of text]"
        if text.hasSuffix(marker) { text.removeLast(marker.count) }
        guard !text.isEmpty else { throw OrraError.decodingError("The local model returned no text.") }
        return text
    }

    private static func temporaryFile(_ data: Data, extension suffix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orra-\(UUID()).\(suffix)")
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw OrraError.localRuntimeMissing("Could not prepare private input for local inference.")
        }
        return url
    }
}
