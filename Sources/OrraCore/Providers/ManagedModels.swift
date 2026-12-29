import CryptoKit
import Foundation
import os

/// Only these repositories and file names may be installed. Remote metadata
/// supplies a revision and content digests, never paths or executable code.
public enum ManagedModel: Hashable, Identifiable, Sendable {
    case whisper(LocalWhisperModel)
    case parakeet, tinyasr, qwen35Base, gemma, qwen, llama, mistral
    /// A file the user picked. Never downloaded, moved or deleted.
    case custom(path: String, speech: Bool)

    public static let speech: [Self] = [.parakeet, .tinyasr] + LocalWhisperModel.allCases.map(Self.whisper)
    public static let text: [Self] = [.qwen35Base, .gemma, .qwen, .llama, .mistral]
    public static let all = speech + text

    /// Settings hold either a known model ID or the absolute path of a custom file.
    public static func text(id: String) -> Self? {
        id.hasPrefix("/") ? .custom(path: id, speech: false) : text.first { $0.id == id }
    }

    public static func speech(id: String) -> Self? {
        id.hasPrefix("/") ? .custom(path: id, speech: true) : speech.first { $0.id == id }
    }

    public var isCustom: Bool {
        if case .custom = self { true } else { false }
    }

    public var isSpeech: Bool {
        if case .custom(_, let speech) = self { speech } else { Self.speech.contains(self) }
    }

    /// Base (non-instruct) next-token completion model optimized for inline Tab autocomplete.
    public var isBaseCompletionModel: Bool {
        self == .qwen35Base
    }

    public var id: String {
        switch self {
        case .whisper(let w): w.rawValue
        case .parakeet: "parakeet-tdt-0.6b-v3-int8"
        case .tinyasr: "tinyasr-en-ru-uk"
        case .qwen35Base: "Qwen3.5-2B-Base.i1-Q4_K_M"
        case .gemma: "gemma-3-1b-it-Q4_K_M"
        case .qwen: "qwen2.5-0.5b-instruct-q4_k_m"
        case .llama: "Llama-3.2-1B-Instruct-Q4_K_M"
        case .mistral: "Mistral-7B-Instruct-v0.3-Q4_K_M"
        case .custom(let path, _): path
        }
    }

    public var title: String {
        switch self {
        case .whisper(let w): w.displayName
        case .parakeet: "Parakeet TDT v3 · 25 languages · 672 MB"
        case .tinyasr: "TinyASR · English/RU/UK · 35 MB"
        case .qwen35Base: "Qwen 3.5 2B Base (Autocomplete) · 1.27 GB"
        case .gemma: "Gemma 3 1B · 806 MB"
        case .qwen: "Qwen 2.5 0.5B · 491 MB"
        case .llama: "Llama 3.2 1B · 808 MB"
        case .mistral: "Mistral 7B v0.3 · 4.37 GB"
        case .custom(let path, _): URL(fileURLWithPath: path).lastPathComponent
        }
    }

    public var repository: String {
        switch self {
        case .whisper: "ggerganov/whisper.cpp"
        case .parakeet: "csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
        case .tinyasr: "TelegramMessenger/TinyASR"
        case .qwen35Base: "mradermacher/Qwen3.5-2B-Base-i1-GGUF"
        case .gemma: "ggml-org/gemma-3-1b-it-GGUF"
        case .qwen: "Qwen/Qwen2.5-0.5B-Instruct-GGUF"
        case .llama: "bartowski/Llama-3.2-1B-Instruct-GGUF"
        case .mistral: "bartowski/Mistral-7B-Instruct-v0.3-GGUF"
        case .custom: ""
        }
    }

    var files: [String] {
        switch self {
        case .parakeet: ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"]
        case .tinyasr: ["models/en-ru-uk.tzf.gz", "models/silero_vad.onnx.gz"]
        case .whisper, .custom: [id]
        default: [id + ".gguf"]
        }
    }

    // The warm completion server is separate from the shared command-line runtime.
    var engines: [String] { isBaseCompletionModel ? [engine, "llama-server"] : [engine] }

    public var engine: String {
        switch self {
        case .whisper: "whisper-cli"
        case .parakeet: "sherpa-onnx-offline"
        case .tinyasr: "tinyasr-cli"
        case .custom(_, let speech): speech ? "whisper-cli" : "llama-server"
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

public enum ModelInstallProgress: Sendable, Equatable {
    case checking
    case downloading(received: Int64, total: Int64)
    case verifying
    case finished
}

extension LocalModelManager {
    func downloadAsset(from url: URL, model: ManagedModel,
                       report: @escaping @Sendable (Int64) -> Void) async throws -> (URL, URLResponse) {
        // Limit updates to roughly one per half-megabyte.
        let lastReport = OSAllocatedUnfairLock(initialState: Int64(0))
        return try await downloadWithProgress(from: url, model: model) { received, _ in
            let notify = lastReport.withLock { last in
                guard received > last, last == 0 || received - last >= 524_288 else { return false }
                last = received
                return true
            }
            if notify { report(received) }
        }
    }

    func location(_ model: ManagedModel) -> URL {
        // Hugging Face's cache and some apps store links to the real file.
        if case .custom(let path, _) = model { return URL(fileURLWithPath: path).resolvingSymlinksInPath() }
        return modelsDirectory.appendingPathComponent(model.id)
    }

    func file(_ name: String, for model: ManagedModel) -> URL {
        switch model {
        case .whisper, .custom: return location(model)
        default: break
        }
        return location(model).appendingPathComponent(URL(fileURLWithPath: name).lastPathComponent)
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
            let expected = Set(model.files.map { URL(fileURLWithPath: $0).lastPathComponent })
            if try names.allSatisfy({ name in
                guard expected.contains(name) else { return false }
                return try fm.attributesOfItem(atPath: target.appendingPathComponent(name).path)[.type] as? FileAttributeType == .typeRegular
            }) { return }
        }
        throw OrraError.networkError("Unexpected files in \(model.id). Orra left them untouched.")
    }

    public func remove(_ model: ManagedModel) throws {
        try beginChange(model)
        defer { endChange(model) }
        if !model.isCustom {
            try checkDestination(model)
            try FileManager.default.removeItem(at: location(model))
        }
        removeUnusedEngine(model)
    }

    /// Check content, not repository timestamps (a README change is not a model update).
    /// Return false if already current. Keep the previous installation live until commit.
    public func install(_ model: ManagedModel, progress: @escaping @Sendable (Double) -> Void) async throws -> Bool {
        try await installWithProgress(model) { state in
            switch state {
            case .checking: progress(0)
            case .downloading(let bytes, let total): progress(min(0.99, Double(bytes) / Double(total)))
            case .verifying: progress(0.99)
            case .finished: progress(1)
            }
        }
    }

    public func installWithProgress(_ model: ManagedModel, progress: @escaping @Sendable (ModelInstallProgress) -> Void) async throws -> Bool {
        try beginChange(model)
        defer { endChange(model) }
        progress(.checking)
        try Task.checkCancellation()
        if model.isCustom {
            let size = max(1, engineSize(model) ?? 0)
            return try await ensureEngine(model) { progress(.downloading(received: min($0, size), total: size)) }
        }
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
        let engineBytes = engineSize(model) ?? 0
        let total = assets.reduce(engineBytes) { $0 + $1.size }
        if engineBytes > 0 { progress(.downloading(received: 0, total: total)) }
        defer { removeUnusedEngine(model) }
        let changed = try await ensureEngine(model) { bytes in
            progress(.downloading(received: min(bytes, engineBytes), total: total))
        }
        try Task.checkCancellation()
        if installed(model) {
            progress(.verifying)
            if try assets.allSatisfy({ try $0.matches(file($0.rfilename, for: model)) }) {
                progress(.finished)
                return changed
            }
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
            progress(.downloading(received: done, total: total))
            let (temp, result) = try await downloadAsset(from: url, model: model) { [done] bytes in
                progress(.downloading(received: done + min(bytes, asset.size), total: total))
            }
            if done + asset.size == total { progress(.verifying) }
            defer { try? fm.removeItem(at: temp) }
            guard (result as? HTTPURLResponse)?.statusCode == 200,
                  result.url?.scheme == "https", try asset.matches(temp) else {
                throw OrraError.networkError("Could not verify \(asset.rfilename). Your previous installation is unchanged.")
            }
            try fm.moveItem(at: temp, to: stage.appendingPathComponent(URL(fileURLWithPath: asset.rfilename).lastPathComponent))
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
        progress(.finished)
        return true
    }
}
