import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum InstalledApps {
    static func identifier(at url: URL) -> String? {
        // iPhone and iPad apps keep the real bundle one level down.
        Bundle(url: url)?.bundleIdentifier ?? Bundle(url: url.appendingPathComponent("WrappedBundle").resolvingSymlinksInPath())?.bundleIdentifier
    }

    /// Finds an app someone typed by name, such as "Safari".
    static func identifier(named name: String) -> String? {
        guard !name.contains("/") else { return nil }
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                       "/System/Cryptexes/App/System/Applications", NSHomeDirectory() + "/Applications"]
        return folders.lazy
            .map { URL(fileURLWithPath: $0).appendingPathComponent(name + ".app") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .compactMap(identifier(at:)).first
    }

    static func url(for identifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
    }

    static func name(for identifier: String) -> String? {
        url(for: identifier).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
    }
}

/// Icon and name for a saved app. Falls back to the saved text when the app isn't installed.
struct AppLabel: View {
    let identifier: String

    var body: some View {
        let url = InstalledApps.url(for: identifier)
        HStack(spacing: 8) {
            Group {
                if let url {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                } else {
                    Image(systemName: "app.dashed").font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
            Text(InstalledApps.name(for: identifier) ?? identifier)
        }
        .help(identifier)
    }
}

/// Choose apps in Finder, drop them here, or type one.
struct AddAppRow: View {
    /// Style rules can also match an app by name. Exclusions need its bundle ID.
    var acceptsNames = false
    let add: (String) -> Void
    @State private var typed = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Choose Apps…", systemImage: "plus", action: choose)
                TextField("App name or bundle ID", text: $typed, prompt: Text("Or type an app name or bundle ID"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addTyped)
                Button("Add", action: addTyped)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let apps = urls.filter { $0.pathExtension == "app" }
            add(apps)
            return !apps.isEmpty
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    private func add(_ urls: [URL]) {
        problem = nil
        for url in urls {
            if let id = InstalledApps.identifier(at: url) { add(id) } else {
                problem = "\(url.deletingPathExtension().lastPathComponent) has no bundle ID, so it can’t be added."
            }
        }
    }

    private func addTyped() {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let id = InstalledApps.identifier(named: text) ?? (acceptsNames || text.contains(".") ? text : nil) else {
            problem = "No app named “\(text)” found. Choose it from Applications instead."
            return
        }
        problem = nil
        typed = ""
        add(id)
    }
}

/// Editable list of bundle IDs, shown as apps.
struct AppList: View {
    @Binding var identifiers: [String]

    var body: some View {
        ForEach(identifiers, id: \.self) { id in
            HStack {
                AppLabel(identifier: id)
                Spacer()
                RemoveButton { identifiers.removeAll { $0 == id } }
            }
        }
        AddAppRow { id in
            guard !identifiers.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) else { return }
            identifiers.append(id)
        }
    }
}

struct RemoveButton: View {
    let action: () -> Void

    var body: some View {
        Button("Remove", systemImage: "trash", role: .destructive, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Remove")
    }
}
