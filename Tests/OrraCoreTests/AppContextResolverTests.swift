import Foundation
import OrraCore
import Testing

@Suite("AppContextResolver & Screen Context")
struct AppContextResolverTests {
    @Test("Resolves built-in bundle styles and respects appAwareEnabled & Raw mode")
    func builtInStyles() {
        #expect(AppContextResolver.resolveStyle(
            defaultStyle: .clean,
            appAwareEnabled: true,
            customRules: [],
            bundleID: "com.tinyspeck.slackmacgap",
            appName: "Slack"
        ) == .chat)

        #expect(AppContextResolver.resolveStyle(
            defaultStyle: .clean,
            appAwareEnabled: true,
            customRules: [],
            bundleID: "com.apple.mail",
            appName: "Mail"
        ) == .email)

        #expect(AppContextResolver.resolveStyle(
            defaultStyle: .clean,
            appAwareEnabled: true,
            customRules: [],
            bundleID: "com.mitchellh.ghostty",
            appName: "Ghostty"
        ) == .aiPrompt)

        // Disabled -> falls back to defaultStyle
        #expect(AppContextResolver.resolveStyle(
            defaultStyle: .clean,
            appAwareEnabled: false,
            customRules: [],
            bundleID: "com.tinyspeck.slackmacgap",
            appName: "Slack"
        ) == .clean)

        // Explicit Raw mode always stays verbatim
        #expect(AppContextResolver.resolveStyle(
            defaultStyle: .raw,
            appAwareEnabled: true,
            customRules: [AppStyleRule(appIdentifier: "Slack", style: .chat)],
            bundleID: "com.tinyspeck.slackmacgap",
            appName: "Slack"
        ) == .raw)
    }

    @Test("Custom rules override built-in defaults by bundleID or appName")
    func customRulePriority() {
        let rules = [
            AppStyleRule(appIdentifier: "Slack", style: .notes),
            AppStyleRule(appIdentifier: "com.linear", style: .aiPrompt)
        ]
        #expect(AppContextResolver.resolveStyle(
            defaultStyle: .clean,
            appAwareEnabled: true,
            customRules: rules,
            bundleID: "com.tinyspeck.slackmacgap",
            appName: "Slack"
        ) == .notes)

        #expect(AppContextResolver.resolveStyle(
            defaultStyle: .clean,
            appAwareEnabled: true,
            customRules: rules,
            bundleID: "com.linear",
            appName: "Linear"
        ) == .aiPrompt)
    }

    @Test("Excludes built-in password managers and user-specified bundle IDs case-insensitively")
    func privacyExclusions() {
        #expect(AppContextResolver.isExcluded(bundleID: "com.1password.1password", userExcluded: []) == true)
        #expect(AppContextResolver.isExcluded(bundleID: "COM.APPLE.KEYCHAINACCESS", userExcluded: []) == true)
        #expect(AppContextResolver.isExcluded(bundleID: "com.bank.app", userExcluded: ["com.bank.app"]) == true)
        #expect(AppContextResolver.isExcluded(bundleID: "com.apple.Notes", userExcluded: []) == false)
        #expect(AppContextResolver.isExcluded(bundleID: nil, userExcluded: ["com.bank.app"]) == false)
    }

    @Test("Screen context is JSON-isolated in user payload, capped to 1500 chars, and opt-in only")
    func screenContextOptInAndIsolation() async throws {
        struct MockSTT: STTProvider {
            func transcribe(audio: AudioCaptureResult, language: String?, hintPrompt: String?) async throws -> String {
                "email krzysztof about the release"
            }
        }
        final class CapturingLLM: LLMProvider, @unchecked Sendable {
            var lastPrompt: PromptPair?
            func complete(prompt: PromptPair) async throws -> String {
                lastPrompt = prompt
                return "Email Krzysztof about the release."
            }
        }

        let processor = DictationProcessor()
        let audio = AudioCaptureResult(samples: [0, 1], durationSeconds: 1.0)
        let longCtx = "Window: Email from Krzysztof\n" + String(repeating: "x", count: 2_000)
        let ctx = DictationContext(
            appName: "Mail",
            bundleID: "com.apple.mail",
            selectedText: nil,
            screenContext: longCtx
        )

        // When includeScreenContext is false (default), screenContext is NOT sent
        let llmOff = CapturingLLM()
        let settingsOff = OrraSettings(style: .clean, appAwareStylesEnabled: true, includeScreenContext: false)
        _ = try await processor.process(audio: audio, settings: settingsOff, stt: MockSTT(), resolveLLM: { llmOff }, context: ctx)
        let jsonOff = try JSONSerialization.jsonObject(with: Data(llmOff.lastPrompt!.user.utf8)) as? [String: Any]
        #expect(jsonOff?["screen_context"] == nil)
        // App-aware style resolved Mail -> Email
        #expect(llmOff.lastPrompt!.system.contains("email"))

        // When includeScreenContext is true, screenContext IS sent in JSON user payload (never system), capped at 1500
        let llmOn = CapturingLLM()
        let settingsOn = OrraSettings(style: .clean, appAwareStylesEnabled: true, includeScreenContext: true)
        _ = try await processor.process(audio: audio, settings: settingsOn, stt: MockSTT(), resolveLLM: { llmOn }, context: ctx)
        #expect(!llmOn.lastPrompt!.system.contains("Krzysztof"))
        let jsonOn = try JSONSerialization.jsonObject(with: Data(llmOn.lastPrompt!.user.utf8)) as? [String: Any]
        let sentCtx = jsonOn?["screen_context"] as? String
        #expect(sentCtx?.contains("Krzysztof") == true)
        #expect(sentCtx?.count == 1_500)
    }
}
