import Foundation
import Testing
@testable import OrraCore

// Opt in after packaging. Exercises the actual download hosts and signed helpers,
// with all weights in a disposable library, independent of the user's selections.
@Test("Live local model downloads and offline inference",
      .enabled(if: ProcessInfo.processInfo.environment["ORRA_LIVE_MODELS"] == "1"))
func engineSmoke() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let app = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/Orra.app")
    let catalog = try #require(EngineCatalog.load(app: app))
    let manager = LocalModelManager(baseDirectory: base, session: .shared, catalog: catalog)
    defer { try? FileManager.default.removeItem(at: base) }
    let url = URL(string: "https://huggingface.co/\(ManagedModel.parakeet.repository)/resolve/47ae16ffe8296c615b38407145d645adf5f9e8c0/test_wavs/en.wav")!
    let (sample, _) = try await URLSession.shared.data(from: url)
    try #require(sample.count == 184608)
    // This fixture is 24 kHz mono PCM. Match Orra's 16 kHz capture format.
    let pcm = sample.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    let audio = AudioCaptureResult(samples: (0..<(pcm.count * 2 / 3)).map { pcm[$0 * 3 / 2] })
    for model in [ManagedModel.parakeet, .gemma, .whisper(.tinyEn)] {
        #expect(!manager.hasEngine(model))
        let changed = try await manager.install(model) { _ in }
        #expect(changed && manager.installed(model))
        let helper = try manager.verifiedEngine(model)
        let repeated = try await manager.install(model) { _ in }
        #expect(!repeated)
        if model == .gemma {
            let engine = try ManagedEngine(model: model, manager: manager)
            let text = try await engine.complete(prompt: PromptPair(system: "Answer in one word.", user: "Reply only with the word blue."))
            #expect(text.lowercased().contains("blue") && !text.contains("[end of text]"))
        } else {
            let engine: STTProvider
            if model == .parakeet {
                engine = try ManagedEngine(model: model, manager: manager)
            } else {
                engine = try LocalWhisperSTTProvider(modelURL: manager.location(model), executablePath: helper.path)
            }
            let text = try await engine.transcribe(audio: audio, language: "en", hintPrompt: nil)
            #expect(text.lowercased().contains("country"))
        }
        try manager.remove(model)
        #expect(!manager.installed(model) && !manager.hasEngine(model))
    }
}
