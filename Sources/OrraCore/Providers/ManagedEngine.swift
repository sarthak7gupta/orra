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

        let modelPath = directory.appendingPathComponent(model.files[0]).path

        // Base completion models (like Qwen 3.5 2B Base) run raw next-token continuation without
        // chat templates, and use GBNF prefix grammar for exact BPE-healed mid-word completion.
        if model.isBaseCompletionModel,
           prompt.maxTokens != nil,
           let data = prompt.user.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let prefix = json["prefix"] as? String {
            return try await completeBaseInline(prefix: prefix, maxOut: prompt.maxTokens ?? 32, modelPath: modelPath)
        }

        // Small local 1B instruct models produce far more coherent inline completions from plain-text
        // Input/Output format than JSON-wrapped prefix objects.
        let effectiveSystem: String
        let effectiveUser: String
        if prompt.maxTokens != nil,
           let data = prompt.user.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let prefix = json["prefix"] as? String {
            let trimmedPrefix = String(prefix.suffix(260))
            effectiveSystem = [
                "You are an inline autocomplete engine. Complete the unfinished text naturally.",
                "Output ONLY the remaining letters and next 3 to 8 words that continue directly after the text.",
                "If the text ends mid-word, finish that word first. Never repeat words already typed. Never explain. Never use quotes.",
                "Example 1:\nInput: Hey Maya, can we move the design \nOutput: review to Friday at 2 PM?",
                "Example 2:\nInput: I would like to sugge\nOutput: st a quick change to the plan.",
                "Example 3:\nInput: Thanks for sending over the updated \nOutput: spec, I will review it today."
            ].joined(separator: "\n")
            effectiveUser = "Input: \(trimmedPrefix)\nOutput:"
        } else {
            effectiveSystem = prompt.system
            effectiveUser = prompt.user
        }

        // Keep the prompt out of process arguments. Gemma folds the system turn into the user turn.
        let input = try Self.temporaryFile(Data(effectiveUser.utf8), extension: "txt")
        defer { try? FileManager.default.removeItem(at: input) }
        let system = try Self.temporaryFile(Data(effectiveSystem.utf8), extension: "txt")
        defer { try? FileManager.default.removeItem(at: system) }
        let maxOut = prompt.maxTokens ?? 2048
        let ctxSize = prompt.maxTokens != nil ? "2048" : "8192"
        let args = ["-m", modelPath,
                    "-cnv", "--single-turn", "--no-display-prompt", "--no-warmup", "--simple-io", "--no-escape",
                    "--system-prompt-file", system.path, "-f", input.path,
                    "-c", ctxSize, "-n", String(maxOut), "--temp", "0.1"]
        var text = try await runLocalEngine(manager.verifiedEngine(model).path, args, timeout: 120)
        let marker = " [end of text]"
        if text.hasSuffix(marker) { text.removeLast(marker.count) }
        guard !text.isEmpty else { throw OrraError.decodingError("The local model returned no text.") }
        return text
    }

    private func completeBaseInline(prefix: String, maxOut: Int, modelPath: String) async throws -> String {
        let trimmedPrefix = String(prefix.suffix(360))
        let partialSplit = AutocompleteEngine.splitTrailingPartialWord(trimmedPrefix)
        let basePrompt: String
        let grammar: String
        if let split = partialSplit {
            basePrompt = split.context.isEmpty ? " " : split.context
            let escaped = split.partialWord
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            grammar = #"root ::= ""# + escaped + #"" [^\n\r<]*"#
        } else {
            basePrompt = trimmedPrefix
            grammar = #"root ::= [^\n\r<]*"#
        }

        // Cap base-model token budget for snappy inline latency (16-32 tokens is plenty for 1 line).
        let baseMaxTokens = min(maxOut, 28)
        let stopTokens = ["\n", "<think>", "<|endoftext|>", "<|im_end|>"]

        var text: String
        if let serverURL = manager.verifiedEngine(named: "llama-server") {
            text = try await LlamaServerClient.shared.complete(
                serverExecutable: serverURL,
                modelPath: modelPath,
                prompt: basePrompt,
                grammar: grammar,
                maxTokens: baseMaxTokens,
                stop: stopTokens
            )
        } else {
            let input = try Self.temporaryFile(Data(basePrompt.utf8), extension: "txt")
            defer { try? FileManager.default.removeItem(at: input) }
            let grammarFile = try Self.temporaryFile(Data(grammar.utf8), extension: "gbnf")
            defer { try? FileManager.default.removeItem(at: grammarFile) }

            let args = [
                "-m", modelPath,
                "-no-cnv", "--single-turn", "--no-display-prompt", "--no-warmup", "--simple-io", "--no-escape",
                "-f", input.path,
                "--grammar-file", grammarFile.path,
                "-c", "1024", "-n", String(baseMaxTokens), "--temp", "0.0",
                "-r", "\n", "-r", "<think>", "-r", "<|endoftext|>", "-r", "<|im_end|>"
            ]
            text = try await runLocalEngine(manager.verifiedEngine(model).path, args, timeout: 15)
        }
        let marker = " [end of text]"
        if text.hasSuffix(marker) { text.removeLast(marker.count) }

        if let split = partialSplit, text.lowercased().hasPrefix(split.partialWord.lowercased()) {
            text = String(text.dropFirst(split.partialWord.count))
        }

        // If the user's prefix is ASCII/Latin, strip any bilingual CJK drift that base models can emit after a sentence.
        let prefixIsASCII = trimmedPrefix.unicodeScalars.allSatisfy { $0.value < 0x0250 }
        if prefixIsASCII, let cjkIdx = text.unicodeScalars.firstIndex(where: { $0.value >= 0x2E80 }) {
            text = String(text[..<cjkIdx]).trimmingCharacters(in: .whitespaces)
        }

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OrraError.decodingError("The local model returned no text.")
        }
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
