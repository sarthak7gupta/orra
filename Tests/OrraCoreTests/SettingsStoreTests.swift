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
