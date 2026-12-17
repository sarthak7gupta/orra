import Foundation

/// Manages one-click download, listing, and deletion of local Whisper GGML models
/// in ~/Library/Application Support/Orra/Models/.
public final class LocalModelManager: @unchecked Sendable {
    public let modelsDirectory: URL
    private let session: URLSession
    private let lock = NSLock()
    private var activeDownloads: [LocalWhisperModel: URLSessionDownloadTask] = [:]

    public init(baseDirectory: URL? = nil, session: URLSession = .shared) {
        if let baseDirectory {
            self.modelsDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.modelsDirectory = appSupport.appendingPathComponent("Orra/Models", isDirectory: true)
        }
        self.session = session
    }

    public func modelURL(for model: LocalWhisperModel) -> URL {
        modelsDirectory.appendingPathComponent(model.rawValue)
    }

    public func isDownloaded(_ model: LocalWhisperModel) -> Bool {
        let url = modelURL(for: model)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 1_000_000
    }

    public func fileSizeBytes(for model: LocalWhisperModel) -> Int64? {
        let url = modelURL(for: model)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return nil
        }
        return size.int64Value
    }

    public func deleteModel(_ model: LocalWhisperModel) throws {
        let url = modelURL(for: model)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Downloads a Whisper GGML model atomically with progress reporting.
    public func download(
        _ model: LocalWhisperModel,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let destination = modelURL(for: model)

        let (tempURL, response) = try await downloadWithProgress(
            from: model.downloadURL,
            model: model,
            onProgress: onProgress
        )

        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tempURL)
            throw OrraError.networkError("Model download failed (HTTP error).")
        }

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: tempURL, to: destination)
        onProgress?(1.0)
        return destination
    }

    public func cancelDownload(_ model: LocalWhisperModel) {
        lock.lock()
        let task = activeDownloads.removeValue(forKey: model)
        lock.unlock()
        task?.cancel()
    }

    private func downloadWithProgress(
        from url: URL,
        model: LocalWhisperModel,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.downloadTask(with: url) { [weak self] tempURL, response, error in
                self?.lock.lock()
                self?.activeDownloads.removeValue(forKey: model)
                self?.lock.unlock()

                if let error {
                    continuation.resume(throwing: OrraError.networkError(error.localizedDescription))
                    return
                }
                guard let tempURL, let response else {
                    continuation.resume(throwing: OrraError.networkError("Empty download response."))
                    return
                }
                // Copy temp file out of URLSession's ephemeral location before callback returns.
                let staged = FileManager.default.temporaryDirectory
                    .appendingPathComponent("orra-model-\(UUID().uuidString).part")
                do {
                    try FileManager.default.moveItem(at: tempURL, to: staged)
                    continuation.resume(returning: (staged, response))
                } catch {
                    continuation.resume(throwing: OrraError.networkError(error.localizedDescription))
                }
            }

            var observation: NSKeyValueObservation?
            if let onProgress {
                observation = task.progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
                    onProgress(progress.fractionCompleted)
                }
            }

            lock.lock()
            activeDownloads[model] = task
            lock.unlock()

            task.resume()
            _ = observation
        }
    }
}

/// Runs local `whisper-cli` (from whisper.cpp / Homebrew) with strict argument arrays
/// (zero shell interpolation) and 0600 temporary WAV files always unlinked in `defer`.
public struct LocalWhisperSTTProvider: STTProvider {
    public let modelURL: URL
    public let executablePath: String

    public init(modelURL: URL, executablePath: String? = nil) throws {
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw OrraError.localModelMissing(modelURL.lastPathComponent)
        }
        guard let resolved = executablePath ?? Self.findWhisperCLI() else {
            throw OrraError.localRuntimeMissing("Install via `brew install whisper-cpp` or switch to Apple Speech (On-Device).")
        }
        self.modelURL = modelURL
        self.executablePath = resolved
    }

    public static func findWhisperCLI() -> String? {
        let candidates = [
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli",
            "/opt/homebrew/bin/whisper-cpp",
            "/usr/local/bin/whisper-cpp"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public func transcribe(
        audio: AudioCaptureResult,
        language: String?,
        hintPrompt: String?
    ) async throws -> String {
        let tempWAV = FileManager.default.temporaryDirectory
            .appendingPathComponent("orra-\(UUID().uuidString).wav")

        // Create private 0600 file and ALWAYS unlink in defer.
        FileManager.default.createFile(
            atPath: tempWAV.path,
            contents: audio.wavData,
            attributes: [.posixPermissions: 0o600]
        )
        defer { try? FileManager.default.removeItem(at: tempWAV) }

        var args = [
            "-m", modelURL.path,
            "-f", tempWAV.path,
            "-nt", // no timestamps
            "-np"  // no prints except result
        ]
        if let language = language?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty {
            args += ["-l", language]
        } else {
            args += ["-l", "auto"]
        }
        if let hintPrompt = hintPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !hintPrompt.isEmpty {
            args += ["--prompt", hintPrompt]
        }

        let execPath = self.executablePath
        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: execPath)
            process.arguments = args
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            do {
                try process.run()
            } catch {
                throw OrraError.localRuntimeMissing(error.localizedDescription)
            }
            process.waitUntilExit()

            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            guard process.terminationStatus == 0 else {
                throw OrraError.audioCaptureFailed("Local Whisper exited with code \(process.terminationStatus).")
            }
            return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }
}
