import Foundation

public struct AppStyleRule: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    /// Bundle identifier (e.g. "com.tinyspeck.slackmacgap") or case-insensitive app name (e.g. "Slack").
    public var appIdentifier: String
    public var style: DictationStyle

    public init(id: UUID = UUID(), appIdentifier: String, style: DictationStyle) {
        self.id = id
        self.appIdentifier = appIdentifier
        self.style = style
    }

    private enum CodingKeys: String, CodingKey { case id, appIdentifier, style }

    /// Forward-compatible decoder: unknown future style values fall back to `.clean`
    /// instead of failing the entire `OrraSettings` decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.appIdentifier = try c.decodeIfPresent(String.self, forKey: .appIdentifier) ?? ""
        let rawStyle = try c.decodeIfPresent(String.self, forKey: .style)
        self.style = rawStyle.flatMap(DictationStyle.init(rawValue:)) ?? .clean
    }
}

public struct DictationContext: Sendable, Equatable {
    public let appName: String?
    public let bundleID: String?
    public let selectedText: String?
    public let screenContext: String?

    public init(
        appName: String? = nil,
        bundleID: String? = nil,
        selectedText: String? = nil,
        screenContext: String? = nil
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.selectedText = selectedText
        self.screenContext = screenContext
    }
}

/// Resolves the effective DictationStyle for the frontmost application and enforces
/// privacy exclusion lists for screen context and autocomplete.
public enum AppContextResolver {
    /// Security-sensitive apps excluded by default from screen-context reading and autocomplete.
    public static let defaultExcludedBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.apple.keychainaccess",
        "com.bitwarden.desktop",
        "com.dashlane.dashlanephonefinal",
        "com.lastpass.LastPass",
        "com.apple.Passwords"
    ]

    /// Built-in app-aware style defaults when `appAwareStylesEnabled` is on.
    public static let builtInBundleStyles: [String: DictationStyle] = [
        // Chat
        "com.tinyspeck.slackmacgap": .chat,
        "com.apple.MobileSMS": .chat,
        "com.hnc.Discord": .chat,
        "net.whatsapp.WhatsApp": .chat,
        "ru.keepcoder.Telegram": .chat,
        // Email
        "com.apple.mail": .email,
        "com.readdle.smartemail-Mac": .email,
        "com.mimestream.Mimestream": .email,
        "com.superhuman.Superhuman": .email,
        // AI & Developer tools
        "com.todesktop.230313mzl4w4u92": .aiPrompt, // Cursor
        "com.microsoft.VSCode": .aiPrompt,
        "com.apple.dt.Xcode": .aiPrompt,
        "com.mitchellh.ghostty": .aiPrompt,
        "com.apple.Terminal": .aiPrompt,
        "com.googlecode.iterm2": .aiPrompt,
        "com.anthropic.claudefordesktop": .aiPrompt,
        "com.openai.chat": .aiPrompt,
        // Notes
        "com.apple.Notes": .notes,
        "md.obsidian": .notes,
        "notion.id": .notes,
        "net.shinyfrog.bear": .notes
    ]

    public static func isExcluded(bundleID: String?, userExcluded: [String]) -> Bool {
        guard let bundleID = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !bundleID.isEmpty else {
            return false
        }
        let lowered = bundleID.lowercased()
        if defaultExcludedBundleIDs.contains(where: { $0.lowercased() == lowered }) {
            return true
        }
        return userExcluded.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowered
        }
    }

    public static func resolveStyle(
        defaultStyle: DictationStyle,
        appAwareEnabled: Bool,
        customRules: [AppStyleRule],
        bundleID: String?,
        appName: String?
    ) -> DictationStyle {
        // Explicit Raw mode always stays verbatim.
        guard appAwareEnabled, defaultStyle != .raw else {
            return defaultStyle
        }

        let cleanBundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let cleanApp = appName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        // 1. User custom rules take priority (match bundleID or appName).
        for rule in customRules {
            let target = rule.appIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !target.isEmpty else { continue }
            if (!cleanBundle.isEmpty && target == cleanBundle) || (!cleanApp.isEmpty && target == cleanApp) {
                return rule.style
            }
        }

        // 2. Built-in bundle defaults.
        if !cleanBundle.isEmpty,
           let matched = builtInBundleStyles.first(where: { $0.key.lowercased() == cleanBundle })?.value {
            return matched
        }

        return defaultStyle
    }
}
