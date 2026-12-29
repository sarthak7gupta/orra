import Foundation

/// Local engines read audio and prompts from private `orra-<UUID>` files, deleted after each run.
/// A crash skips that, so the next launch removes whatever was left.
public enum InferenceTempFiles {
    public static func removeAbandoned(in directory: URL = FileManager.default.temporaryDirectory) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
            let file = directory.appendingPathComponent(name)
            guard name.hasPrefix("orra-"), ["wav", "txt", "gbnf", "json"].contains(file.pathExtension),
                  UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.dropFirst(5))) != nil else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}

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

    func transcribe(audio: AudioCaptureResult, languages: [String], hintPrompt: String?) async throws -> String {
        let wav = try Self.temporaryFile(audio.wavData, extension: "wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        struct Result: Decodable { let text: String }
        switch model {
        case .parakeet:
            let args = ["--tokens=\(directory.path)/tokens.txt", "--model-type=nemo_transducer",
                        "--encoder=\(directory.path)/encoder.int8.onnx", "--decoder=\(directory.path)/decoder.int8.onnx",
                        "--joiner=\(directory.path)/joiner.int8.onnx", "--num-threads=4", wav.path]
            let json = try await runLocalEngine(manager.verifiedEngine(model).path, args, timeout: 120)
            return try JSONDecoder().decode(Result.self, from: Data(json.utf8)).text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .tinyasr:
            let lang = languages.first?
                .split(whereSeparator: { $0 == "-" || $0 == "_" })
                .first
                .map { String($0).lowercased() } ?? "en"
            var args = [
                "--model=\(directory.path)/en-ru-uk.tzf.gz",
                "--vad=\(directory.path)/silero_vad.onnx.gz",
                "--lang=\(lang.isEmpty ? "en" : lang)",
                "--threads=4"
            ]
            var contextFile: URL?
            if let hint = hintPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
                let file = try Self.temporaryFile(Data(hint.utf8), extension: "txt")
                contextFile = file
                args.append("--context-file=\(file.path)")
            }
            defer { if let contextFile { try? FileManager.default.removeItem(at: contextFile) } }
            args.append(wav.path)
            let json = try await runLocalEngine(manager.verifiedEngine(model).path, args, timeout: 120)
            return try JSONDecoder().decode(Result.self, from: Data(json.utf8)).text.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            throw OrraError.localModelMissing(model.title)
        }
    }

    func complete(prompt: PromptPair) async throws -> String {
        guard !model.isSpeech else { throw OrraError.localModelMissing("Text model") }

        let modelPath = manager.file(model.files[0], for: model).path

        // Base completion models (like Qwen 3.5 2B Base) and custom files run raw next-token continuation without
        // chat templates, and use GBNF prefix grammar for exact BPE-healed mid-word completion.
        if model.isBaseCompletionModel || model.isCustom,
           prompt.maxTokens != nil,
           let data = prompt.user.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let prefix = json["prefix"] as? String {
            let request = BaseCompletion(
                prefix: prefix,
                suffix: json["suffix"] as? String ?? "",
                app: json["target_app"] as? String,
                title: json["window_title"] as? String,
                conversation: json["conversation"] as? String,
                style: DictationStyle(rawValue: json["style"] as? String ?? "") ?? .clean,
                budget: prompt.maxTokens ?? 48
            )
            return try await completeBaseInline(request, modelPath: modelPath)
        }

        // The warm autocomplete server, with thinking off. The command-line engine reloads the model every time.
        if model.isBaseCompletionModel {
            return try await LocalEditor(manager: manager).complete(prompt: prompt)
        }
        if model.isCustom {
            return try await LlamaServerClient.custom.chat(prompt, manager: manager, model: model)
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
        text = try text.withoutThinking()
        guard !text.isEmpty else { throw OrraError.decodingError("The local model returned no text.") }
        return text
    }

    private func completeBaseInline(_ request: BaseCompletion, modelPath: String) async throws -> String {
        if let result = try await LlamaServerClient.serving(model).complete(request, manager: manager, model: model) {
            return result
        }
        guard !model.isCustom else { throw OrraError.localRuntimeMissing("Install the engine for \(model.title) in Local Models.") }

        // Older installations may only have the signed command-line helper.
        let input = try Self.temporaryFile(Data(request.prompt.suffix(950).utf8), extension: "txt")
        defer { try? FileManager.default.removeItem(at: input) }
        let grammarFile = try Self.temporaryFile(Data(request.grammar.utf8), extension: "gbnf")
        defer { try? FileManager.default.removeItem(at: grammarFile) }
        let args = [
            "-m", modelPath, "-no-cnv", "--single-turn", "--no-display-prompt", "--no-warmup",
            "--simple-io", "--no-escape", "-f", input.path, "--grammar-file", grammarFile.path,
            "-c", "4096", "-n", String(request.maxTokens), "--temp", "0.0", "--repeat-penalty", "1.0"
        ] + BaseCompletion.stop.flatMap { ["-r", $0] }
        var text = try await runLocalEngine(manager.verifiedEngine(model).path, args, timeout: 15)
        let marker = " [end of text]"
        if text.hasSuffix(marker) { text.removeLast(marker.count) }
        return try request.continuation(text, hitLimit: false)
    }

    private static func temporaryFile(_ data: Data, extension suffix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orra-\(UUID()).\(suffix)")
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw OrraError.localRuntimeMissing("Could not prepare private input for local inference.")
        }
        return url
    }
}
