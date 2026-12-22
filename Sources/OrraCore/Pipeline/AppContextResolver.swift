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
        "com.apple.Passwords",
        "org.keepassxc.keepassxc",
        "me.proton.pass.electron",
        "com.markmcguill.strongbox",
        "com.markmcguill.strongbox.pro",
        "in.sinew.Enpass-Desktop",
        "in.sinew.Enpass-Desktop.App",
        "com.keepersecurity.passwordmanager",
        "com.callpod.keepermac.lite",
        "com.nordsec.nordpass"
    ]

    /// Built-in app-aware style defaults when `appAwareStylesEnabled` is on.
    public static let builtInBundleStyles: [String: DictationStyle] = [
        // Chat
        "com.tinyspeck.slackmacgap": .chat,
        "com.apple.MobileSMS": .chat,
        "com.hnc.Discord": .chat,
        "net.whatsapp.WhatsApp": .chat,
        "ru.keepcoder.Telegram": .chat,
        "com.microsoft.teams2": .chat,
        "org.whispersystems.signal-desktop": .chat,
        "us.zoom.xos": .chat,
        // Email
        "com.apple.mail": .email,
        "com.readdle.smartemail-Mac": .email,
        "com.mimestream.Mimestream": .email,
        "com.superhuman.electron": .email,
        "com.superhuman.mail": .email,
        "com.microsoft.Outlook": .email,
        "org.mozilla.thunderbird": .email,
        // AI & Developer tools
        "com.todesktop.230313mzl4w4u92": .aiPrompt, // Cursor
        "com.microsoft.VSCode": .aiPrompt,
        "com.apple.dt.Xcode": .aiPrompt,
        "com.mitchellh.ghostty": .aiPrompt,
        "com.apple.Terminal": .aiPrompt,
        "com.googlecode.iterm2": .aiPrompt,
        "com.anthropic.claudefordesktop": .aiPrompt,
        "com.openai.chat": .aiPrompt,
        "com.openai.codex": .aiPrompt, // ChatGPT, newer builds
        "com.google.GeminiMacOS": .aiPrompt,
        "ai.perplexity.macv3": .aiPrompt,
        "com.qwen.chat": .aiPrompt,
        "ai.elementlabs.lmstudio": .aiPrompt,
        "jan.ai.app": .aiPrompt,
        "com.t3tools.t3code": .aiPrompt,
        "com.google.antigravity": .aiPrompt,
        "com.google.antigravity-ide": .aiPrompt,
        "dev.zed.Zed": .aiPrompt,
        "dev.warp.Warp-Stable": .aiPrompt,
        "net.kovidgoyal.kitty": .aiPrompt,
        "com.github.wez.wezterm": .aiPrompt,
        "org.alacritty": .aiPrompt,
        // Browsers: any kind of writing, so plain cleanup
        "com.apple.Safari": .clean,
        "com.google.Chrome": .clean,
        "company.thebrowser.Browser": .clean, // Arc
        "company.thebrowser.dia": .clean,
        "com.ardia.browser": .clean,
        "org.mozilla.firefox": .clean,
        "com.microsoft.edgemac": .clean,
        "com.brave.Browser": .clean,
        "com.operasoftware.Opera": .clean,
        "com.vivaldi.Vivaldi": .clean,
        "app.zen-browser.zen": .clean,
        "com.kagi.kagimacOS": .clean, // Orion
        "com.duckduckgo.macos.browser": .clean,
        // Documents
        "com.apple.Pages": .clean,
        "com.apple.TextEdit": .clean,
        "com.microsoft.Word": .clean,
        // Notes
        "com.apple.Notes": .notes,
        "md.obsidian": .notes,
        "notion.id": .notes,
        "net.shinyfrog.bear": .notes,
        "com.apple.Stickies": .notes,
        "com.lukilabs.lukiapp": .notes, // Craft
        "com.evernote.Evernote": .notes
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
