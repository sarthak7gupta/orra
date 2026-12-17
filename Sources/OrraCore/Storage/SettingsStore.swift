import Foundation

/// Persists non-secret Orra settings and local dictation history in ~/Library/Application Support/Orra/.
/// Secrets (API keys) are NEVER stored here — they live in KeychainStore.
public final class SettingsStore: @unchecked Sendable {
    private let baseDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.baseDirectory = appSupport.appendingPathComponent("Orra", isDirectory: true)
        }

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    private var settingsURL: URL { baseDirectory.appendingPathComponent("settings.json") }
    private var historyURL: URL { baseDirectory.appendingPathComponent("history.json") }

    public func loadSettings() -> OrraSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let decoded = try? decoder.decode(OrraSettings.self, from: data) else {
            return OrraSettings()
        }
        return decoded
    }

    public func saveSettings(_ settings: OrraSettings) {
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: settingsURL, options: [.atomic])
    }

    public func loadHistory() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: historyURL),
              let decoded = try? decoder.decode([HistoryEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    public func saveHistory(_ history: [HistoryEntry]) {
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        // Keep last 500 entries.
        let capped = Array(history.prefix(500))
        guard let data = try? encoder.encode(capped) else { return }
        try? data.write(to: historyURL, options: [.atomic])
    }
}
