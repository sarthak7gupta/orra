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
    /// Quitting mid-install skips its cleanup and can leave gigabytes. Call at launch, before any install can start.
    public func removeAbandonedDownloads() {
        let engines = engineURL(named: "").standardizedFileURL
        for folder in [modelsDirectory, engines] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                let id = if folder == engines { name }
                    else if name.hasPrefix(".install-") { String(name.dropFirst(9)) }
                    else if name.hasPrefix("."), name.hasSuffix(".part") { String(name.dropLast(5).suffix(36)) }
                    else { "" }
                guard UUID(uuidString: id) != nil else { continue }
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    func engineURL(_ model: ManagedModel) -> URL {
        engineURL(named: model.engine)
    }

    func engineURL(named name: String) -> URL {
        modelsDirectory.appendingPathComponent(".engines").appendingPathComponent(name)
    }

    public func engineSize(_ model: ManagedModel) -> Int64? {
        guard let catalog else { return nil }
        return model.engines.filter { !hasEngine(named: $0) }.compactMap { catalog.files[$0]?.size }.reduce(0, +)
    }

    public func hasEngine(_ model: ManagedModel) -> Bool {
        model.engines.allSatisfy { hasEngine(named: $0) }
    }

    private func hasEngine(named name: String) -> Bool {
        guard let pin = catalog?.files[name] else { return false }
        let path = engineURL(named: name).path
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return attrs?[.type] as? FileAttributeType == .typeRegular &&
            (attrs?[.size] as? NSNumber)?.int64Value == pin.size && FileManager.default.isExecutableFile(atPath: path)
    }

    func verifiedEngine(_ model: ManagedModel) throws -> URL {
        guard let url = verifiedEngine(named: model.engine) else {
            throw OrraError.localRuntimeMissing("Choose Update in Local Models to install or repair \(model.engine).")
        }
        return url
    }

    func verifiedEngine(named name: String) -> URL? {
        guard let pin = catalog?.files[name] else { return nil }
        let url = engineURL(named: name)
        guard FileManager.default.isExecutableFile(atPath: url.path),
              (try? pin.matches(url)) == true else {
            return nil
        }
        return url
    }

    func ensureEngine(_ model: ManagedModel, progress: @escaping @Sendable (Int64) -> Void) async throws -> Bool {
        var completed: Int64 = 0
        for name in model.engines where verifiedEngine(named: name) == nil {
            guard let catalog, let pin = catalog.files[name] else {
                throw OrraError.localRuntimeMissing("Open the packaged Orra.app to install local engines.")
            }
            let offset = completed
            try await installEngine(model, name: name, catalog: catalog, pin: pin) { progress(offset + $0) }
            completed += pin.size
        }
        return completed > 0
    }

    private func installEngine(_ model: ManagedModel, name: String, catalog: EngineCatalog,
                               pin: EngineCatalog.Asset, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let fm = FileManager.default
        let target = engineURL(named: name)
        let directory = target.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw OrraError.localRuntimeMissing("Unexpected engine directory.")
        }
        let stage = directory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        let source = catalog.source.appendingPathComponent(name)
        if source.isFileURL {
            try fm.copyItem(at: source, to: stage)
        } else {
            let (temp, response) = try await downloadAsset(from: source, model: model, report: progress)
            defer { try? fm.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
                throw OrraError.networkError("Cannot download \(name) from the Orra release.")
            }
            try fm.moveItem(at: temp, to: stage)
        }
        try Task.checkCancellation()
        guard try pin.matches(stage) else {
            throw OrraError.networkError("Could not verify \(name). Installation stopped.")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stage.path)
        try Task.checkCancellation()
        guard rename(stage.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func removeUnusedEngine(_ model: ManagedModel) {
        for name in model.engines {
            guard !knownModels.contains(where: { $0.engines.contains(name) && installed($0) }) else { continue }
            let url = engineURL(named: name)
            if (try? FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.type] as? FileAttributeType) == .typeDirectory {
                _ = unlink(url.path)
            }
        }
    }
}
