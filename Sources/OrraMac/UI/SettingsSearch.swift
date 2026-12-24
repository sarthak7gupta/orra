import AppKit
import SwiftUI

/// One searchable setting. `section` is the title of the section it lives in, which is also its scroll target.
struct SettingsEntry: Identifiable, Equatable {
    let title: String
    let tab: DashboardTab
    var section: String?
    var keywords = ""

    var id: String { "\(tab.rawValue)/\(section ?? "")/\(title)" }

    static func matching(_ query: String) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let hits = all.filter { entry in
            let text = "\(entry.title) \(entry.section ?? "") \(entry.tab.rawValue) \(entry.keywords)"
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        // Settings whose own name matches come before ones found by section or keyword.
        let named = hits.filter { entry in words.allSatisfy { entry.title.localizedStandardContains($0) } }
        return named + hits.filter { !named.contains($0) }
    }

    static let all: [Self] = DashboardTab.allCases.map { Self(title: $0.rawValue, tab: $0) } + [
        .init(title: "Microphone, Accessibility and Input Monitoring", tab: .home, section: "Permissions", keywords: "access allow privacy"),
        .init(title: "Pause Orra", tab: .home, section: "Control", keywords: "stop disable off"),
        .init(title: "Local Only", tab: .home, section: "Control", keywords: "offline cloud privacy"),
        .init(title: "Voice Dictation", tab: .home, section: "Features", keywords: "speech talk enable"),
        .init(title: "Text Completion", tab: .home, section: "Features", keywords: "autocomplete tab suggestions"),
        .init(title: "Edit Selected Text", tab: .home, section: "Features", keywords: "shorten grammar tone rewrite"),
        .init(title: "Status", tab: .home, section: "Status", keywords: "models ready test check"),
        .init(title: "Save history", tab: .history, keywords: "privacy dictations clear delete"),
        .init(title: "Default Style", tab: .styles, section: "Default Style", keywords: "clean email chat notes raw custom prompt tone"),
        .init(title: "App Styles", tab: .styles, section: "App Styles", keywords: "presets rules per app switch bundle id"),
        .init(title: "Screen Context", tab: .styles, section: "Screen Context", keywords: "privacy window title"),
        .init(title: "Private Apps", tab: .styles, section: "Private Apps", keywords: "exclude block privacy password bundle id"),
        .init(title: "Dictation delivery", tab: .styles, section: "Insertion Mode", keywords: "sentence by sentence all at once streaming"),
        .init(title: "Wake phrase", tab: .styles, section: "Command Mode", keywords: "hey orra voice command"),
        .init(title: "Spoken languages", tab: .styles, section: "Language", keywords: "english spanish hindi multilingual detect"),
        .init(title: "Tab Autocomplete", tab: .autocomplete, section: "Context-Aware Tab Autocomplete", keywords: "enable suggestions ghost text"),
        .init(title: "Accept Key", tab: .autocomplete, section: "Context-Aware Tab Autocomplete", keywords: "tab shortcut keyboard"),
        .init(title: "Prediction Length", tab: .autocomplete, section: "Context-Aware Tab Autocomplete", keywords: "words short medium long"),
        .init(title: "Predict while typing", tab: .autocomplete, section: "Context-Aware Tab Autocomplete"),
        .init(title: "Visual Context", tab: .autocomplete, section: "Visual Context", keywords: "screen recording ocr window"),
        .init(title: "Autocomplete model", tab: .autocomplete, section: "Dedicated Fast Model", keywords: "provider api key qwen base url"),
        .init(title: "Disabled Apps", tab: .autocomplete, section: "Disabled Apps (In Addition to IDEs & Terminals)", keywords: "exclude block bundle id"),
        .init(title: "Auto-correct", tab: .autocorrect, section: "Local Learning Auto-Correct", keywords: "enable spelling typos fix"),
        .init(title: "Learn vocabulary and typing patterns", tab: .autocorrect, section: "Local Learning Auto-Correct", keywords: "names jargon"),
        .init(title: "Undo with Backspace", tab: .autocorrect, section: "Local Learning Auto-Correct", keywords: "revert delete"),
        .init(title: "Learned Profile", tab: .autocorrect, section: "Learned Profile (On This Mac)", keywords: "reset clear export"),
        .init(title: "Dictionary", tab: .dictionary, section: "Dictionary (Custom Spellings)", keywords: "words names replacement"),
        .init(title: "Snippets", tab: .dictionary, section: "Snippets (Voice Expansions)", keywords: "trigger shortcut expansion"),
        .init(title: "Speech models", tab: .models, section: "Speech recognition", keywords: "parakeet whisper install download delete"),
        .init(title: "Text models", tab: .models, section: "Text cleanup, commands and autocomplete", keywords: "qwen gemma llama mistral install download delete"),
        .init(title: "Your own models", tab: .models, section: "Your own models", keywords: "custom ollama lm studio gguf file"),
        .init(title: "Talk Key", tab: .providers, section: "Hotkey, Launch & Clipboard", keywords: "hotkey shortcut fn globe keyboard"),
        .init(title: "Launch at login", tab: .providers, section: "Hotkey, Launch & Clipboard", keywords: "startup open"),
        .init(title: "Preserve clipboard", tab: .providers, section: "Hotkey, Launch & Clipboard", keywords: "copy paste"),
        .init(title: "Input Device", tab: .providers, section: "Microphone & Audio Hygiene", keywords: "microphone mic"),
        .init(title: "AirPods HFP Protection", tab: .providers, section: "Microphone & Audio Hygiene", keywords: "bluetooth headphones built-in mic"),
        .init(title: "Auto-duck system audio", tab: .providers, section: "Microphone & Audio Hygiene", keywords: "volume music lower mute"),
        .init(title: "Speech-to-Text provider", tab: .providers, section: "Stage 1 — Speech-to-Text (STT)", keywords: "parakeet whisper apple speech groq openai gemini api key base url model"),
        .init(title: "AI Cleanup provider", tab: .providers, section: "Stage 2 — AI Cleanup & Command Mode (LLM)", keywords: "same as autocomplete llm claude anthropic openai gemini grok groq ollama api key base url model")
    ]
}

/// A form section that settings search can scroll to.
struct SearchableSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Section { content } header: { Text(title).id(title) }
    }
}

struct SettingsSearchField: View {
    @Binding var query: String
    let focus: FocusState<Bool>.Binding
    let move: (Int) -> Void
    let open: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search settings", text: $query)
                .textFieldStyle(.plain)
                .focused(focus)
                // Pressing "/" again while already here shouldn't search for it.
                .onChange(of: query) { _, text in if text.hasPrefix("/") { query = String(text.dropFirst()) } }
                .onSubmit(open)
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onExitCommand { query = ""; focus.wrappedValue = false }
            if !query.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            } else if !focus.wrappedValue {
                Text("/")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(.quaternary, in: .rect(cornerRadius: 4))
                    .help("Press / to search")
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(.quinary, in: .rect(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(focus.wrappedValue ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.separator)) }
        .contentShape(.rect)
        .onTapGesture { focus.wrappedValue = true }
        .background(SlashKey { focus.wrappedValue = true })
    }
}

/// Calls back when "/" is pressed in this window while no text is being edited.
private struct SlashKey: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) { view.action = action }

    final class Monitor: NSView {
        var action: () -> Void = {}
        private var token: Any?
        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let token { NSEvent.removeMonitor(token) }
            // A new window would otherwise focus the search field.
            window?.initialFirstResponder = self
            token = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Some keyboards type "/" with Shift.
                guard let self, let window, event.window === window, event.characters == "/",
                      event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                      !(window.firstResponder is NSText) else { return event }
                action()
                return nil
            }
        }
    }
}
