import CryptoKit
import Foundation

/// Only these repositories and file names may be installed. Remote metadata
/// supplies a revision and content digests, never paths or executable code.
public enum ManagedModel: Hashable, Identifiable, Sendable {
    case whisper(LocalWhisperModel)
    case parakeet, gemma, qwen, llama, mistral

    public static let speech: [Self] = [.parakeet] + LocalWhisperModel.allCases.map(Self.whisper)
    public static let text: [Self] = [.gemma, .qwen, .llama, .mistral]
    public static let all = speech + text

    public var id: String {
        switch self {
        case .whisper(let w): w.rawValue
        case .parakeet: "parakeet-tdt-0.6b-v3-int8"
        case .gemma: "gemma-3-1b-it-Q4_K_M"
        case .qwen: "qwen2.5-0.5b-instruct-q4_k_m"
        case .llama: "Llama-3.2-1B-Instruct-Q4_K_M"
        case .mistral: "Mistral-7B-Instruct-v0.3-Q4_K_M"
        }
    }

    public var title: String {
        switch self {
        case .whisper(let w): w.displayName
        case .parakeet: "Parakeet TDT v3 · 25 languages · 672 MB"
        case .gemma: "Gemma 3 1B · 806 MB"
        case .qwen: "Qwen 2.5 0.5B · 491 MB"
        case .llama: "Llama 3.2 1B · 808 MB"
        case .mistral: "Mistral 7B v0.3 · 4.37 GB"
        }
    }

    public var repository: String {
        switch self {
        case .whisper: "ggerganov/whisper.cpp"
        case .parakeet: "csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
        case .gemma: "ggml-org/gemma-3-1b-it-GGUF"
        case .qwen: "Qwen/Qwen2.5-0.5B-Instruct-GGUF"
        case .llama: "bartowski/Llama-3.2-1B-Instruct-GGUF"
        case .mistral: "bartowski/Mistral-7B-Instruct-v0.3-GGUF"
        }
    }

    var files: [String] {
        switch self {
        case .parakeet: ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"]
        case .whisper: [id]
        default: [id + ".gguf"]
        }
    }

    public var engine: String {
        switch self {
        case .whisper: "whisper-cli"
        case .parakeet: "sherpa-onnx-offline"
        default: "llama-completion"
        }
    }

}

private struct Snapshot: Decodable {
    let sha: String
    let siblings: [File]
    struct File: Decodable {
        struct LFS: Decodable { let sha256: String }
        let rfilename: String
        let size: Int64
        let blobId: String
        let lfs: LFS?

        func matches(_ url: URL) throws -> Bool {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, values.fileSize == Int(size) else { return false }
            if let lfs { return try LocalModelManager.sha256Hex(ofFileAt: url) == lfs.sha256 }
            // Small non-LFS token tables use the repository's Git blob ID.
            guard rfilename == "tokens.txt", size <= 4_000_000 else { return false }
            let blob = try Data("blob \(size)\0".utf8) + Data(contentsOf: url)
            return Insecure.SHA1.hash(data: blob).map { String(format: "%02x", $0) }.joined() == blobId
        }
    }
}

final class TransferProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var lastReport: Int64 = 0
    init(_ report: @escaping @Sendable (Int64) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        // Do not enqueue UI work for every network packet.
        let notify = lock.withLock {
            guard totalBytesWritten - lastReport >= 1_048_576 else { return false }
            lastReport = totalBytesWritten
            return true
        }
        if notify { report(totalBytesWritten) }
    }
}

extension LocalModelManager {
    func location(_ model: ManagedModel) -> URL {
        modelsDirectory.appendingPathComponent(model.id)
    }

    func file(_ name: String, for model: ManagedModel) -> URL {
        if case .whisper = model { return location(model) }
        return location(model).appendingPathComponent(name)
    }

    public func installed(_ model: ManagedModel) -> Bool {
        model.files.allSatisfy { name in
            let attrs = try? FileManager.default.attributesOfItem(atPath: file(name, for: model).path)
            return attrs?[.type] as? FileAttributeType == .typeRegular &&
                (attrs?[.size] as? NSNumber)?.int64Value ?? 0 > (name == "tokens.txt" ? 0 : Self.minimumModelSizeBytes)
        }
    }

    // Never swap out or recursively delete a directory containing unrelated files.
    private func checkDestination(_ model: ManagedModel) throws {
        let target = location(model)
        let fm = FileManager.default
        guard fm.fileExists(atPath: target.path) else { return }
        let type = try fm.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType
        if case .whisper = model {
            if type == .typeRegular { return }
        } else if type == .typeDirectory {
            let names = try fm.contentsOfDirectory(atPath: target.path)
            if try names.allSatisfy({ name in
                guard model.files.contains(name) else { return false }
                return try fm.attributesOfItem(atPath: target.appendingPathComponent(name).path)[.type] as? FileAttributeType == .typeRegular
            }) { return }
        }
        throw OrraError.networkError("Unexpected files in \(model.id). Orra left them untouched.")
    }

    public func remove(_ model: ManagedModel) throws {
        try beginChange(model)
        defer { endChange(model) }
        try checkDestination(model)
        try FileManager.default.removeItem(at: location(model))
        removeUnusedEngine(model)
    }

    /// Check content, not repository timestamps (a README change is not a model update).
    /// Return false if already current. Keep the previous installation live until commit.
    public func install(_ model: ManagedModel, progress: @escaping @Sendable (Double) -> Void) async throws -> Bool {
        try beginChange(model)
        defer { endChange(model) }
        try Task.checkCancellation()
        try checkDestination(model)
        let meta = URL(string: "https://huggingface.co/api/models/\(model.repository)?blobs=true")!
        let (data, response) = try await session.data(for: URLRequest(url: meta, cachePolicy: .reloadIgnoringLocalCacheData))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw OrraError.networkError("Cannot check \(model.title) on Hugging Face.")
        }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        guard snapshot.sha.count == 40, snapshot.sha.allSatisfy(\.isHexDigit) else {
            throw OrraError.networkError("Invalid model revision.")
        }
        let assets = try model.files.map { name in
            guard let asset = snapshot.siblings.first(where: { $0.rfilename == name }),
                  asset.size > (name == "tokens.txt" ? 0 : Self.minimumModelSizeBytes),
                  asset.size <= (name == "tokens.txt" ? 4_000_000 : 6_000_000_000),
                  name == "tokens.txt" || asset.lfs?.sha256.count == 64 else {
                throw OrraError.networkError("Missing or invalid model metadata for \(name).")
            }
            return asset
        }
        let engineBytes = hasEngine(model) ? 0 : catalog?.files[model.engine]?.size ?? 0
        let total = assets.reduce(engineBytes) { $0 + $1.size }
        let changed = try await ensureEngine(model) { bytes in
            progress(min(0.99, Double(min(bytes, engineBytes)) / Double(total)))
        }
        defer { removeUnusedEngine(model) }
        try Task.checkCancellation()
        if installed(model), try assets.allSatisfy({ try $0.matches(file($0.rfilename, for: model)) }) {
            return changed
        }
        let fm = FileManager.default
        try fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        if let available = try modelsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           available < total - engineBytes {
            throw OrraError.networkError("Insufficient free space for \(model.title).")
        }

        let stage = modelsDirectory.appendingPathComponent(".install-\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        var done = engineBytes
        for asset in assets {
            try Task.checkCancellation()
            let url = URL(string: "https://huggingface.co/\(model.repository)/resolve/\(snapshot.sha)/\(asset.rfilename)")!
            let delegate = TransferProgress { [done] bytes in
                progress(min(0.99, Double(done + bytes) / Double(total)))
            }
            let (temp, result) = try await session.download(from: url, delegate: delegate)
            defer { try? fm.removeItem(at: temp) }
            guard (result as? HTTPURLResponse)?.statusCode == 200,
                  result.url?.scheme == "https", try asset.matches(temp) else {
                throw OrraError.networkError("Could not verify \(asset.rfilename). Your previous installation is unchanged.")
            }
            try fm.moveItem(at: temp, to: stage.appendingPathComponent(asset.rfilename))
            done += asset.size
        }
        try Task.checkCancellation()
        let target = location(model)
        let source: URL
        if case .whisper = model { source = stage.appendingPathComponent(model.id) }
        else { source = stage }
        if fm.fileExists(atPath: target.path) {
            try checkDestination(model)
            guard renamex_np(source.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try fm.moveItem(at: source, to: target)
        }
        progress(1)
        return true
    }
}
