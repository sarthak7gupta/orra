import CryptoKit
import Foundation

/// Manages one-click download, integrity verification, atomic installation, and deletion
/// of local speech and text models in ~/Library/Application Support/Orra/Models/.
public final class LocalModelManager: @unchecked Sendable {
    public static let minimumModelSizeBytes: Int64 = 1_000_000

    private struct ActiveDownload {
        let id: UUID
        let task: URLSessionDownloadTask
        let observation: NSKeyValueObservation?
    }

    public let modelsDirectory: URL
    let session: URLSession
    private let lock = NSLock()
    let catalog: EngineCatalog?
    private var changing = Set<String>()
    private var custom = Set<ManagedModel>()

    /// Files from other apps that still need an engine.
    public func setCustomModels(_ models: [CustomModel]) {
        lock.withLock { custom = Set(models.map(\.managed)) }
    }

    var knownModels: [ManagedModel] { ManagedModel.all + lock.withLock { custom } }

    func beginChange(_ model: ManagedModel) throws {
        guard lock.withLock({ changing.insert(model.engine).inserted }) else {
            throw OrraError.networkError("Another model using this engine is being changed. Try again when it finishes.")
        }
    }

    func endChange(_ model: ManagedModel) {
        _ = lock.withLock { changing.remove(model.engine) }
    }

    private var activeDownloads: [ManagedModel: ActiveDownload] = [:]

    public convenience init(baseDirectory: URL? = nil, session: URLSession = .shared) {
        self.init(baseDirectory: baseDirectory, session: session, catalog: EngineCatalog.load(app: Bundle.main.bundleURL))
    }

    init(baseDirectory: URL?, session: URLSession, catalog: EngineCatalog?) {
        self.catalog = catalog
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
        guard let size = fileSizeBytes(for: model) else { return false }
        return size > Self.minimumModelSizeBytes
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
        try beginChange(.whisper(model))
        defer { endChange(.whisper(model)) }
        let url = modelURL(for: model)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
            removeUnusedEngine(.whisper(model))
        }
    }

    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func downloadWithProgress(
        from url: URL,
        model: ManagedModel,
        downloadID: UUID = UUID(),
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> (URL, URLResponse) {
        let stagedDir = self.modelsDirectory

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.downloadTask(with: url) { [weak self] tempURL, response, error in
                    self?.clearActiveDownload(model: model, matching: downloadID)

                    if let urlErr = error as? URLError, urlErr.code == .cancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if let error {
                        continuation.resume(throwing: OrraError.networkError(error.localizedDescription))
                        return
                    }
                    guard let tempURL, let response else {
                        continuation.resume(throwing: OrraError.networkError("Empty download response."))
                        return
                    }

                    // Stage beside destination so replaceItemAt/moveItem is same-volume atomic.
                    let staged = stagedDir.appendingPathComponent(".\(model.id).\(downloadID.uuidString).part")
                    do {
                        try FileManager.default.moveItem(at: tempURL, to: staged)
                        continuation.resume(returning: (staged, response))
                    } catch {
                        continuation.resume(throwing: OrraError.networkError(error.localizedDescription))
                    }
                }

                // Count received bytes even when the CDN omits Content-Length.
                let observation = task.observe(\.countOfBytesReceived, options: [.new]) { task, change in
                    guard let received = change.newValue else { return }
                    onProgress(received, task.countOfBytesExpectedToReceive)
                }

                lock.lock()
                if let previous = activeDownloads[model] {
                    previous.observation?.invalidate()
                    previous.task.cancel()
                }
                activeDownloads[model] = ActiveDownload(id: downloadID, task: task, observation: observation)
                lock.unlock()

                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            self.cancelDownloadIfMatching(model: model, id: downloadID)
        }
    }

    private func clearActiveDownload(model: ManagedModel, matching id: UUID) {
        lock.lock()
        let active: ActiveDownload?
        if activeDownloads[model]?.id == id {
            active = activeDownloads.removeValue(forKey: model)
        } else {
            active = nil
        }
        lock.unlock()
        active?.observation?.invalidate()
    }

    private func cancelDownloadIfMatching(model: ManagedModel, id: UUID) {
        lock.lock()
        let active: ActiveDownload?
        if activeDownloads[model]?.id == id {
            active = activeDownloads.removeValue(forKey: model)
        } else {
            active = nil
        }
        lock.unlock()
        active?.observation?.invalidate()
        active?.task.cancel()
    }
}

/// Runs local `whisper-cli` (from whisper.cpp / Homebrew) with strict argument arrays,
/// concurrent pipe draining (zero 64 KB pipe deadlock), Task cancellation, timeout,
/// and 0600 temporary WAV files always unlinked in `defer`.
public struct LocalWhisperSTTProvider: STTProvider {
    public let modelURL: URL
    public let executablePath: String
    public let timeoutSeconds: Double

    public init(
        modelURL: URL,
        executablePath: String? = nil,
        timeoutSeconds: Double = 60.0
    ) throws {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: modelURL.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value > LocalModelManager.minimumModelSizeBytes else {
            throw OrraError.localModelMissing(modelURL.lastPathComponent)
        }
        guard let resolved = executablePath ?? Self.findWhisperCLI() else {
            throw OrraError.localRuntimeMissing("Choose Update in Local Models or switch to Apple Speech.")
        }
        self.modelURL = modelURL
        self.executablePath = resolved
        self.timeoutSeconds = timeoutSeconds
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
        languages: [String],
        hintPrompt: String?
    ) async throws -> String {
        let tempWAV = FileManager.default.temporaryDirectory
            .appendingPathComponent("orra-\(UUID().uuidString).wav")

        // Create private 0600 file and verify creation succeeded.
        let created = FileManager.default.createFile(
            atPath: tempWAV.path,
            contents: audio.wavData,
            attributes: [.posixPermissions: 0o600]
        )
        guard created else {
            throw OrraError.audioCaptureFailed("Failed to create temporary audio buffer for local Whisper.")
        }
        defer { try? FileManager.default.removeItem(at: tempWAV) }

        var args = [
            "-m", modelURL.path,
            "-f", tempWAV.path,
            "-nt", // no timestamps
            "-np"  // no prints except result
        ]
        if let hintPrompt = hintPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !hintPrompt.isEmpty {
            args += ["--prompt", hintPrompt]
        }

        let wanted = languages.map(SpeechLanguage.base)
        guard wanted.count > 1 else {
            return try await run(args + ["-l", wanted.first ?? "auto"])
        }

        // Detection can land on a language nobody chose, mostly in short clips. Then try the chosen ones.
        let report = tempWAV.deletingPathExtension().appendingPathExtension("json")
        guard FileManager.default.createFile(atPath: report.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw OrraError.audioCaptureFailed("Failed to create temporary audio buffer for local Whisper.")
        }
        defer { try? FileManager.default.removeItem(at: report) }
        args += ["-ojf", "-of", report.deletingPathExtension().path]
        let detected = try await run(args + ["-l", "auto"])
        guard let language = WhisperReport(report)?.result.language, !wanted.contains(language) else { return detected }
        var best = (text: detected, confidence: -1.0)
        // shortcut: the first 3 chosen languages, rank them by detection probability if whisper-cli ever reports it
        for language in wanted.prefix(3) {
            let text = try await run(args + ["-l", language])
            if let confidence = WhisperReport(report)?.confidence, confidence > best.confidence { best = (text, confidence) }
        }
        return best.text
    }

    private func run(_ args: [String]) async throws -> String {
        try await runLocalEngine(executablePath, args, timeout: timeoutSeconds)
            .replacingOccurrences(of: "[BLANK_AUDIO]", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct WhisperReport: Decodable {
        struct Result: Decodable { let language: String }
        struct Segment: Decodable { let tokens: [Token] }
        struct Token: Decodable { let p: Double }
        let result: Result
        let transcription: [Segment]

        var confidence: Double {
            let values = transcription.flatMap(\.tokens).map(\.p)
            return values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
        }

        init?(_ file: URL) {
            // A token can end inside a multi-byte character, which is not valid UTF-8 on its own.
            guard let data = try? Data(contentsOf: file),
                  let report = try? JSONDecoder().decode(Self.self, from: Data(String(decoding: data, as: UTF8.self).utf8)) else { return nil }
            self = report
        }
    }
}

func runLocalEngine(_ execPath: String, _ processArgs: [String], timeout: Double) async throws -> String {
    try Task.checkCancellation()
    final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        private var timedOut = false
        var wasCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
        var didTimeout: Bool {
            lock.lock()
            defer { lock.unlock() }
            return timedOut
        }
        func terminateWithEscalation(_ proc: Process) {
            guard proc.isRunning else { return }
            let pid = proc.processIdentifier
            proc.terminate()
            // Escalate to SIGKILL after 1s if an unresponsive subprocess ignores SIGTERM.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                if proc.isRunning && pid > 0 {
                    kill(pid, SIGKILL)
                }
            }
        }
        func set(_ proc: Process) {
            lock.lock()
            process = proc
            let shouldTerminate = cancelled || timedOut
            lock.unlock()
            if shouldTerminate {
                terminateWithEscalation(proc)
            }
        }
        func cancel() {
            lock.lock()
            cancelled = true
            let proc = process
            lock.unlock()
            if let proc {
                terminateWithEscalation(proc)
            }
        }
        func markTimeout() {
            lock.lock()
            timedOut = true
            let proc = process
            lock.unlock()
            if let proc {
                terminateWithEscalation(proc)
            }
        }
    }
    let box = ProcessBox()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: execPath)
                process.arguments = processArgs
                process.standardInput = FileHandle.nullDevice
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe
                box.set(process)
                // Drain BOTH stdout and stderr concurrently so pipes can NEVER deadlock at 64 KB.
                let group = DispatchGroup()
                final class DataBox: @unchecked Sendable { var data = Data() }
                let outBox = DataBox()
                let errBox = DataBox()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let watchdog = DispatchWorkItem {
                    box.markTimeout()
                }
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + timeout,
                    execute: watchdog
                )
                do {
                    try process.run()
                } catch {
                    watchdog.cancel()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    continuation.resume(throwing: OrraError.localRuntimeMissing(error.localizedDescription))
                    return
                }
                // Handle cancellation that arrived right before process.run() launched.
                if box.wasCancelled || box.didTimeout {
                    box.terminateWithEscalation(process)
                }
                process.waitUntilExit()
                watchdog.cancel()
                // Bounded wait so descendants retaining pipe handles can never hang indefinitely.
                let waitResult = group.wait(timeout: .now() + 2.0)
                if box.wasCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if box.didTimeout {
                    continuation.resume(throwing: OrraError.audioCaptureFailed("Local inference timed out."))
                    return
                }
                // Do not touch outBox/errBox if background pipe readers are still running.
                guard waitResult == .success else {
                    continuation.resume(throwing: OrraError.audioCaptureFailed("Local inference output pipe timed out."))
                    return
                }
                guard process.terminationStatus == 0 else {
                    // Engine diagnostics can contain prompts or transcripts.
                    let engine = URL(fileURLWithPath: execPath).lastPathComponent
                    continuation.resume(throwing: OrraError.localRuntimeMissing("\(engine) exited with status \(process.terminationStatus)."))
                    return
                }
                let raw = (String(data: outBox.data, encoding: .utf8) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: raw)
            }
        }
    } onCancel: {
        box.cancel()
    }
}
