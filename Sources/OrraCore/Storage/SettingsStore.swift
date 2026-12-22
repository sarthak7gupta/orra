import Foundation

/// Thread-safe persistence for non-secret Orra settings and local dictation history
/// in ~/Library/Application Support/Orra/. Secrets live exclusively in KeychainStore.
public final class SettingsStore: @unchecked Sendable {
    public static let maxHistoryEntries = 500

    private let baseDirectory: URL
    private let lock = NSLock()

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.baseDirectory = appSupport.appendingPathComponent("Orra", isDirectory: true)
        }
        // Tighten folders created by earlier builds before anything is saved.
        restrict(self.baseDirectory, to: 0o700)
    }

    private func restrict(_ url: URL, to mode: Int) {
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// The owner-only folder protects the file until its own mode is set.
    private func writePrivate(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        restrict(baseDirectory, to: 0o700)
        try data.write(to: url, options: [.atomic])
        restrict(url, to: 0o600)
    }

    private var settingsURL: URL { baseDirectory.appendingPathComponent("settings.json") }
    private var corruptSettingsBackupURL: URL { baseDirectory.appendingPathComponent("settings.corrupt.json") }
    private var historyURL: URL { baseDirectory.appendingPathComponent("history.json") }

    public func loadSettings() -> OrraSettings {
        lock.lock()
        defer { lock.unlock() }

        guard let data = try? Data(contentsOf: settingsURL) else {
            return OrraSettings()
        }
        do {
            return try makeDecoder().decode(OrraSettings.self, from: data)
        } catch {
            // Preserve corrupt file for user recovery before falling back to defaults.
            try? FileManager.default.removeItem(at: corruptSettingsBackupURL)
            try? writePrivate(data, to: corruptSettingsBackupURL)
            return OrraSettings()
        }
    }

    @discardableResult
    public func saveSettings(_ settings: OrraSettings) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        do {
            let data = try makeEncoder().encode(settings)
            try writePrivate(data, to: settingsURL)
            return true
        } catch {
            return false
        }
    }

    public func loadHistory() -> [HistoryEntry] {
        lock.lock()
        defer { lock.unlock() }

        guard let data = try? Data(contentsOf: historyURL),
              let decoded = try? makeDecoder().decode([HistoryEntry].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(Self.maxHistoryEntries))
    }

    @discardableResult
    public func saveHistory(_ history: [HistoryEntry]) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        do {
            let capped = Array(history.lazy.filter { !$0.sessionOnly }.prefix(Self.maxHistoryEntries))
            let data = try makeEncoder().encode(capped)
            try writePrivate(data, to: historyURL)
            return true
        } catch {
            return false
        }
    }

    /// Keep the caller's full history intact if the atomic write fails.
    public func deleteHistoryEntry(id: UUID, from history: [HistoryEntry]) -> [HistoryEntry]? {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return history }
        var remaining = history
        remaining.remove(at: index)
        return saveHistory(remaining) ? remaining : nil
    }

    private func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    private func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }
}
