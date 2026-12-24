import Foundation
import OrraCore
import Testing

@Suite("SettingsStore & Forward-Compatible Decoding")
struct SettingsStoreTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orra-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("OrraSettings decodes empty JSON and unknown enum values without wiping defaults")
    func forwardCompatibleDecoding() throws {
        let empty = try JSONDecoder().decode(OrraSettings.self, from: Data("{}".utf8))
        #expect(empty == OrraSettings())

        let partialJSON = """
        {
          "sttProvider": "future_engine_v9",
          "llmProvider": "unknown_llm",
          "style": "email",
          "appStyleRules": [{"id": "00000000-0000-0000-0000-000000000002", "appIdentifier": "Slack", "style": "future_style_v9"}],
          "excludedBundleIDs": ["com.bank.app"],
          "dictionary": [{"id": "00000000-0000-0000-0000-000000000001", "spoken": "aura", "replacement": "Orra"}]
        }
        """
        let decoded = try JSONDecoder().decode(OrraSettings.self, from: Data(partialJSON.utf8))
        #expect(decoded.sttProvider == .appleSpeech)
        #expect(decoded.llmProvider == .none)
        #expect(decoded.style == .email)
        #expect(decoded.appStyleRules.count == 1)
        #expect(decoded.appStyleRules[0].style == .clean)
        #expect(decoded.excludedBundleIDs == ["com.bank.app"])
        #expect(decoded.dictionary.count == 1)
        #expect(decoded.dictionary[0].replacement == "Orra")
    }

    @Test("Round-trip settings, corrupt JSON backup, and 500-entry history cap")
    func persistenceAndHistoryCap() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SettingsStore(baseDirectory: dir)

        // Round-trip settings
        var settings = OrraSettings(triggerKey: .rightOption, style: .aiPrompt)
        settings.dictionary = [DictionaryEntry(spoken: "café", replacement: "Café 🚀")]
        #expect(store.saveSettings(settings) == true)
        #expect(store.loadSettings() == settings)

        // Corrupt JSON backs up settings.corrupt.json and returns defaults
        let settingsFile = dir.appendingPathComponent("settings.json")
        try Data("{corrupt json".utf8).write(to: settingsFile)
        #expect(store.loadSettings() == OrraSettings())
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("settings.corrupt.json").path))

        // 500-entry history cap
        let entries = (0..<550).map { i in
            HistoryEntry(rawText: "raw \(i)", finalText: "final \(i)", style: .clean, durationSeconds: 1.0)
        }
        #expect(store.saveHistory(entries) == true)
        let loadedHistory = store.loadHistory()
        #expect(loadedHistory.count == 500)
        #expect(loadedHistory.first?.finalText == "final 0")
    }

    @Test("Settings and history are readable only by their owner, including files from older builds")
    func privatePermissions() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func mode(_ url: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        let history = dir.appendingPathComponent("history.json")
        try Data("[]".utf8).write(to: history)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: history.path)
        let store = SettingsStore(baseDirectory: dir)
        #expect(try mode(dir) == 0o700)
        #expect(store.saveHistory([]) && store.saveSettings(OrraSettings()))
        #expect(try mode(history) == 0o600)
        #expect(try mode(dir.appendingPathComponent("settings.json")) == 0o600)
    }

    @Test("Dictations made with history off are never written, even when other entries are saved or deleted")
    func sessionOnlyHistory() throws {
        let old = try JSONDecoder().decode(OrraSettings.self, from: Data("{}".utf8))
        #expect(old.saveHistory)
        var off = OrraSettings()
        off.saveHistory = false
        #expect(try !JSONDecoder().decode(OrraSettings.self, from: JSONEncoder().encode(off)).saveHistory)

        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(baseDirectory: dir)
        let saved = (0..<500).map { HistoryEntry(rawText: "r\($0)", finalText: "f\($0)", style: .clean, durationSeconds: 1) }
        var secret = HistoryEntry(rawText: "private", finalText: "private", style: .clean, durationSeconds: 1)
        secret.sessionOnly = true
        // A session-only entry must not push a saved one past the limit either.
        #expect(store.saveHistory([secret] + saved))
        #expect(store.loadHistory().map(\.id) == saved.map(\.id))
        let remaining = try #require(store.deleteHistoryEntry(id: saved[0].id, from: [secret] + saved))
        #expect(remaining.first == secret)
        let onDisk = try String(contentsOf: dir.appendingPathComponent("history.json"), encoding: .utf8)
        #expect(!onDisk.contains("private"))
    }

    @Test("Launch removes abandoned inference files and nothing else")
    func abandonedTempFiles() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let abandoned = ["wav", "txt", "gbnf"].map { "orra-\(UUID().uuidString).\($0)" }
        let kept = ["orra-notes.txt", "orra-\(UUID().uuidString).pdf", "\(UUID().uuidString).wav"]
        for name in abandoned + kept { try Data("x".utf8).write(to: dir.appendingPathComponent(name)) }
        InferenceTempFiles.removeAbandoned(in: dir)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: dir.path)) == Set(kept))
    }

    @Test("Launch clears installs left by a crash and keeps models, engines and other files")
    func abandonedDownloads() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID().uuidString
        let kept = ["gemma/gemma.gguf", "ggml-base.en.bin", ".install-notes/a", ".notes.part", "\(id)/a", ".engines/llama-server"]
        let abandoned = [".install-\(id)/encoder.int8.onnx", ".gemma-3-1b-it-Q4_K_M.\(id).part", ".engines/\(id)"]
        for path in kept + abandoned {
            let url = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        LocalModelManager(baseDirectory: dir).removeAbandonedDownloads()
        for path in kept { #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(path).path), "\(path)") }
        for path in abandoned { #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(path).path), "\(path)") }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".install-\(id)").path))
    }

    @Test("Cleanup set to the autocomplete model follows it, needs one model, and survives a restart")
    func sharedModel() throws {
        var settings = OrraSettings(llmProvider: .anthropic)
        settings.autocomplete = AutocompleteSettings(enabled: true, provider: .managed, model: ManagedModel.qwen35Base.id)
        settings.syncCleanupModel()
        #expect(settings.llmProvider == .anthropic)

        settings.cleanupUsesAutocompleteModel = true
        settings.syncCleanupModel()
        #expect(settings.llmProvider == .managed && settings.llmModel == ManagedModel.qwen35Base.id)
        #expect(settings.requiredModels.keys.filter { $0.managed?.isSpeech == false }.count == 1)

        settings.autocomplete.provider = .customOpenAI
        settings.autocomplete.customBaseURL = "http://localhost:1234/v1"
        settings.syncCleanupModel()
        #expect(settings.llmProvider == .customOpenAI && settings.llmCustomBaseURL == "http://localhost:1234/v1")
        #expect(try JSONDecoder().decode(OrraSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test("Deleting a search result preserves duplicates and unrelated entries after reopening")
    func deleteHistoryEntry() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(baseDirectory: dir)
        let entries = ["same", "other", "same"].map {
            HistoryEntry(rawText: $0, finalText: $0, style: .clean, durationSeconds: 1)
        }
        #expect(store.saveHistory(entries))
        let selected = try #require(entries.filter { $0.finalText == "same" }.last)
        let remaining = try #require(store.deleteHistoryEntry(id: selected.id, from: entries))
        #expect(remaining.map(\.id) == [entries[0].id, entries[1].id])
        let reopened = SettingsStore(baseDirectory: dir).loadHistory()
        #expect(reopened.map(\.id) == remaining.map(\.id))
        #expect(store.deleteHistoryEntry(id: selected.id, from: reopened) == reopened)
        let invalid = SettingsStore(baseDirectory: dir.appendingPathComponent("history.json"))
        #expect(invalid.deleteHistoryEntry(id: entries[0].id, from: reopened) == nil)
        #expect(store.loadHistory() == reopened)
    }
}
