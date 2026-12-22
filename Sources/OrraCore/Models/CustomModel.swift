import CoreServices
import Foundation

/// A model file another app downloaded. Orra reads it in place and never changes or deletes it.
public struct CustomModel: Codable, Hashable, Identifiable, Sendable {
    public let path: String
    public let name: String
    public let speech: Bool

    public var id: String { path }
    public var managed: ManagedModel { .custom(path: path, speech: speech) }

    /// The first bytes decide what the file is. Ollama's files have no extension.
    public init(file: URL, name: String? = nil) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        switch try handle.read(upToCount: 4) {
        case Data("GGUF".utf8): speech = false
        case Data("lmgg".utf8): speech = true // whisper.cpp
        default: throw OrraError.unsupportedModelFile(file.lastPathComponent)
        }
        path = file.path
        self.name = name ?? file.deletingPathExtension().lastPathComponent
    }
}

/// Model files already on this Mac. Looks at names only; a file is opened when the user picks it.
public struct FoundModel: Hashable, Identifiable, Sendable {
    public let url: URL
    public let name: String
    public let source: String
    public var id: String { url.path }

    public static func all(home: URL = FileManager.default.homeDirectoryForCurrentUser, spotlight: Bool = true) -> [Self] {
        var found = ollama(home.appendingPathComponent(".ollama/models"))
        // Spotlight skips hidden folders and caches.
        for (folder, source) in [(".lmstudio/models", "LM Studio"), (".cache/lm-studio/models", "LM Studio"),
                                 (".cache/huggingface/hub", "Hugging Face"), ("Library/Caches/llama.cpp", "llama.cpp")] {
            let files = FileManager.default.enumerator(at: home.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            for case let url as URL in files ?? .init() where isModel(url.lastPathComponent) {
                found.append(Self(url: url, name: url.deletingPathExtension().lastPathComponent, source: source))
            }
        }
        if spotlight, let query = MDQueryCreate(nil, "kMDItemFSName == '*.gguf'c || kMDItemFSName == 'ggml-*.bin'c" as CFString, nil, nil),
           MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) {
            for index in 0..<MDQueryGetResultCount(query) {
                let item = unsafeBitCast(MDQueryGetResultAtIndex(query, index), to: MDItem.self)
                guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
                let url = URL(fileURLWithPath: path)
                guard isModel(url.lastPathComponent), !path.contains("/Application Support/Orra/") else { continue }
                found.append(Self(url: url, name: url.deletingPathExtension().lastPathComponent, source: appFolder(url)))
            }
        }
        var seen = Set<String>()
        return found
            .filter { seen.insert($0.url.resolvingSymlinksInPath().path).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func isModel(_ file: String) -> Bool {
        let name = file.lowercased()
        guard name.hasSuffix(".gguf") || (name.hasPrefix("ggml-") && name.hasSuffix(".bin")) else { return false }
        // Image encoders are not language models. llama.cpp opens a split model from its first part.
        if name.contains("mmproj") { return false }
        return name.range(of: #"-\d{5}-of-\d{5}\.gguf$"#, options: .regularExpression) == nil || name.contains("-00001-of-")
    }

    private static func appFolder(_ url: URL) -> String {
        let parts = url.pathComponents
        if let index = parts.firstIndex(of: "Application Support"), index + 2 < parts.count { return parts[index + 1] }
        return url.deletingLastPathComponent().lastPathComponent
    }

    /// Ollama names files by digest. The manifests, stored as registry/owner/model/tag, hold the names.
    private static func ollama(_ models: URL) -> [Self] {
        struct Manifest: Decodable {
            struct Layer: Decodable { let mediaType: String; let digest: String }
            let layers: [Layer]
        }
        return ["manifests", "manifests-v2"].flatMap { folder -> [Self] in
            let files = FileManager.default.enumerator(at: models.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            return (files?.allObjects as? [URL] ?? []).compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let layer = (try? JSONDecoder().decode(Manifest.self, from: data))?.layers
                        .first(where: { $0.mediaType == "application/vnd.ollama.image.model" }),
                      layer.digest.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil else { return nil }
                let blob = models.appendingPathComponent("blobs/" + layer.digest.replacingOccurrences(of: ":", with: "-"))
                guard FileManager.default.fileExists(atPath: blob.path) else { return nil }
                return Self(url: blob, name: "\(url.deletingLastPathComponent().lastPathComponent):\(url.lastPathComponent)", source: "Ollama")
            }
        }
    }
}
