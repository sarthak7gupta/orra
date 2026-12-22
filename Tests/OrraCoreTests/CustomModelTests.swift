import Foundation
import Testing
@testable import OrraCore

@Suite("Model files from other apps", .serialized)
struct CustomModelTests {
    private func home() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ data: Data, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    @Test("Finds Ollama models by name and skips files that can't be used")
    func discovery() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let ollama = home.appendingPathComponent(".ollama/models")
        let hash = String(repeating: "a", count: 64)
        try write(Data("GGUF".utf8), ollama.appendingPathComponent("blobs/sha256-\(hash)"))
        func manifest(_ tag: String, digest: String) throws {
            try write(Data(#"{"layers":[{"mediaType":"application/vnd.ollama.image.model","digest":"\#(digest)"}]}"#.utf8),
                      ollama.appendingPathComponent("manifests/registry.ollama.ai/library/llama3.2/\(tag)"))
        }
        try manifest("3b", digest: "sha256:\(hash)")
        try manifest("gone", digest: "sha256:" + String(repeating: "b", count: 64))
        try manifest("evil", digest: "sha256:../../../../etc/passwd")
        for name in ["pub/qwen/Qwen.gguf", "pub/qwen/mmproj-Qwen.gguf", "big/Big-00001-of-00002.gguf", "big/Big-00002-of-00002.gguf", "notes.txt"] {
            try write(Data("GGUF".utf8), home.appendingPathComponent(".lmstudio/models/\(name)"))
        }
        #expect(FoundModel.all(home: home, spotlight: false).map { "\($0.name) \($0.source)" }
                == ["Big-00001-of-00002 LM Studio", "llama3.2:3b Ollama", "Qwen LM Studio"])
    }

    @Test("Reads the file type from its contents, and removing a model keeps the file")
    func fileTypes() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let text = home.appendingPathComponent("sha256-abc"), speech = home.appendingPathComponent("ggml.bin"), other = home.appendingPathComponent("a.gguf")
        try write(Data("GGUF".utf8) + Data(count: 1_100_000), text)
        try write(Data("lmgg".utf8), speech)
        try write(Data("PK".utf8), other)
        #expect(try CustomModel(file: text, name: "llama").speech == false)
        #expect(try CustomModel(file: speech).speech)
        #expect(throws: OrraError.unsupportedModelFile("a.gguf")) { try CustomModel(file: other) }

        let model = try CustomModel(file: text)
        let manager = LocalModelManager(baseDirectory: home.appendingPathComponent("Models"))
        #expect(manager.installed(model.managed) && !manager.hasEngine(model.managed))
        try manager.remove(model.managed)
        #expect(FileManager.default.fileExists(atPath: text.path))

        var settings = OrraSettings(llmProvider: .managed, llmModel: model.id)
        settings.customModels = [model]
        settings.autocomplete.provider = .managed
        settings.autocomplete.model = model.id
        #expect(try JSONDecoder().decode(OrraSettings.self, from: JSONEncoder().encode(settings)) == settings)
        #expect(settings.autocomplete.usesLocalBaseModel)
    }

    @Test("Whisper retries with the chosen languages when it detects another one")
    func languageRetry() async throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let model = home.appendingPathComponent("m.bin"), tool = home.appendingPathComponent("whisper")
        try write(Data(count: 1_100_000), model)
        // Detects Portuguese, and is surest of its Spanish transcript.
        try write(Data(#"""
        #!/bin/sh
        while [ $# -gt 0 ]; do case "$1" in -l) l=$2;; -of) o=$2;; esac; shift; done
        d=$l; p=0.4; [ $l = auto ] && d=pt; [ $l = es ] && p=0.9
        [ -n "$o" ] && printf '{"result":{"language":"%s"},"transcription":[{"tokens":[{"text":"\303","p":%s}]}]}' $d $p > "$o.json"
        echo "heard $l"
        """#.utf8), tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let whisper = try LocalWhisperSTTProvider(modelURL: model, executablePath: tool.path)
        func hear(_ languages: [String]) async throws -> String {
            try await whisper.transcribe(audio: AudioCaptureResult(samples: [0, 1]), languages: languages, hintPrompt: nil)
        }
        #expect(try await hear([]) == "heard auto")
        #expect(try await hear(["fr"]) == "heard fr")
        #expect(try await hear(["en", "pt-BR"]) == "heard auto")
        #expect(try await hear(["en", "es", "fr"]) == "heard es")
    }

    /// ORRA_LIVE_CUSTOM_TEXT and ORRA_LIVE_CUSTOM_SPEECH: model files. ORRA_LIVE_WAV: Spanish speech, 16 kHz mono.
    @Test("Custom files run on the real engines",
          .enabled(if: ProcessInfo.processInfo.environment["ORRA_LIVE_CUSTOM_TEXT"] != nil))
    func live() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = try home()
        defer { LlamaServerClient.shutdownSync(); try? FileManager.default.removeItem(at: home) }
        let app = URL(fileURLWithPath: "/Applications/Orra/Orra.app")
        let manager = LocalModelManager(baseDirectory: home, session: .shared, catalog: EngineCatalog.load(app: app))
        let store = InMemorySecretStore(secrets: [:])

        let text = try CustomModel(file: URL(fileURLWithPath: env["ORRA_LIVE_CUSTOM_TEXT"]!)).managed
        #expect(try await manager.install(text) { _ in })
        try await ModelProbe.text(.managed, text.id, "").run(localOnly: true, secrets: store, manager: manager)
        let llm = try #require(try ProviderFactory.makeLLM(settings: OrraSettings(llmProvider: .managed, llmModel: text.id), secrets: store, modelManager: manager))
        let start = Date()
        let cleaned = try await llm.complete(prompt: TextPipeline.buildCommandModePrompt(
            instruction: TextEdit.allCases[0].instruction, selectedText: "their going to the the store tomorow at three", activeAppName: nil))
        print("CUSTOM edit:", cleaned, Date().timeIntervalSince(start))
        #expect(!cleaned.contains("think>"))
        let next = try await llm.complete(prompt: AutocompleteEngine.buildPrompt(
            prefix: "Thank you for your ", suffix: "", appName: nil, style: .clean, predictionLength: .short))
        print("CUSTOM tab:", next)
        #expect(!next.isEmpty)

        let speech = try CustomModel(file: URL(fileURLWithPath: env["ORRA_LIVE_CUSTOM_SPEECH"]!)).managed
        #expect(try await manager.install(speech) { _ in })
        let stt = try ProviderFactory.makeSTT(settings: OrraSettings(sttProvider: .localWhisper, sttModel: speech.id), secrets: store, modelManager: manager)
        let samples = try Data(contentsOf: URL(fileURLWithPath: env["ORRA_LIVE_WAV"]!)).dropFirst(4096)
            .withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        for languages in [["en", "es"], ["fr", "de"]] {
            let heard = try await stt.transcribe(audio: AudioCaptureResult(samples: samples), languages: languages, hintPrompt: nil)
            print("CUSTOM speech:", languages, heard)
            #expect(!heard.isEmpty)
        }
    }
}
