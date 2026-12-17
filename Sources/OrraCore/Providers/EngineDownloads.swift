import Foundation

/// Pins are part of the signed app. Model metadata cannot select an executable or its digest.
struct EngineCatalog: Sendable {
    struct Asset: Decodable, Sendable {
        let sha256: String
        let size: Int64

        func matches(_ url: URL) throws -> Bool {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.size] as? NSNumber)?.int64Value == size else { return false }
            return try LocalModelManager.sha256Hex(ofFileAt: url) == sha256
        }
    }

    let files: [String: Asset]
    let source: URL

    static func load(app: URL) -> Self? {
        struct Manifest: Decodable {
            let version: String
            let files: [String: Asset]
            let local: Bool?
        }
        let url = app.appendingPathComponent("Contents/Resources/Engines.plist")
        guard let data = try? Data(contentsOf: url),
              let pins = try? PropertyListDecoder().decode(Manifest.self, from: data) else { return nil }
        let local = app.deletingLastPathComponent().appendingPathComponent("engines-\(pins.version)")
        let remote = URL(string: "https://github.com/sarthak7gupta/orra/releases/download/v\(pins.version)")!
        let useLocal = pins.local == true && FileManager.default.fileExists(atPath: local.path)
        return Self(files: pins.files, source: useLocal ? local : remote)
    }
}

extension LocalModelManager {
    func engineURL(_ model: ManagedModel) -> URL {
        modelsDirectory.appendingPathComponent(".engines").appendingPathComponent(model.engine)
    }

    public func engineSize(_ model: ManagedModel) -> Int64? { catalog?.files[model.engine]?.size }

    public func hasEngine(_ model: ManagedModel) -> Bool {
        guard let pin = catalog?.files[model.engine] else { return false }
        let path = engineURL(model).path
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return attrs?[.type] as? FileAttributeType == .typeRegular &&
            (attrs?[.size] as? NSNumber)?.int64Value == pin.size && FileManager.default.isExecutableFile(atPath: path)
    }

    func verifiedEngine(_ model: ManagedModel) throws -> URL {
        let url = engineURL(model)
        guard hasEngine(model), let pin = catalog?.files[model.engine], (try? pin.matches(url)) == true else {
            throw OrraError.localRuntimeMissing("Choose Update in Local Models to install or repair \(model.engine).")
        }
        return url
    }

    func verifiedEngine(named name: String) -> URL? {
        guard let pin = catalog?.files[name] else { return nil }
        let url = modelsDirectory.appendingPathComponent(".engines").appendingPathComponent(name)
        guard FileManager.default.isExecutableFile(atPath: url.path),
              (try? pin.matches(url)) == true else {
            return nil
        }
        return url
    }

    func ensureEngine(_ model: ManagedModel, progress: @escaping @Sendable (Int64) -> Void) async throws -> Bool {
        guard let catalog, let pin = catalog.files[model.engine] else {
            throw OrraError.localRuntimeMissing("Open the packaged Orra.app to install local engines.")
        }
        if (try? verifiedEngine(model)) != nil { return false }
        let fm = FileManager.default
        let target = engineURL(model)
        let directory = target.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw OrraError.localRuntimeMissing("Unexpected engine directory.")
        }
        let stage = directory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        let source = catalog.source.appendingPathComponent(model.engine)
        if source.isFileURL {
            try fm.copyItem(at: source, to: stage)
        } else {
            let (temp, response) = try await downloadAsset(from: source, model: model, report: progress)
            defer { try? fm.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
                throw OrraError.networkError("Cannot download \(model.engine) from the Orra release.")
            }
            try fm.moveItem(at: temp, to: stage)
        }
        try Task.checkCancellation()
        guard try pin.matches(stage) else {
            throw OrraError.networkError("Could not verify \(model.engine). Installation stopped.")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stage.path)
        try Task.checkCancellation()
        guard rename(stage.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return true
    }

    func removeUnusedEngine(_ model: ManagedModel) {
        guard !ManagedModel.all.contains(where: { $0.engine == model.engine && installed($0) }) else { return }
        // Only unlink the known helper, never recursively remove a directory.
        let url = engineURL(model)
        if (try? FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.type] as? FileAttributeType) == .typeDirectory {
            _ = unlink(url.path)
        }
    }
}
