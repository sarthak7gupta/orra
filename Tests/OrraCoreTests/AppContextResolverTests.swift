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

    @Test("A saved language keeps real codes and turns anything else into auto-detect")
    func savedLanguage() throws {
        #expect(SpeechLanguage.valid(["es", "EN", "pt-BR", "zh_TW", " es ", "Spanish", "xx", "", "-", "en-\u{0}"]) == ["es", "en", "pt-BR", "zh_TW"])
        func load(_ json: String) throws -> [String] { try JSONDecoder().decode(OrraSettings.self, from: Data(json.utf8)).languages }
        #expect(try load(#"{"language":"en, es"}"#) == ["en", "es"])
        #expect(try load(#"{"language":""}"#) == [])
        #expect(try load(#"{"languages":["fr"],"language":"en"}"#) == ["fr"])
        #expect(try load(String(decoding: JSONEncoder().encode(OrraSettings(languages: ["hi", "en"])), as: UTF8.self)) == ["hi", "en"])
        let names = SpeechLanguage.codes.map(SpeechLanguage.name)
        #expect(Set(names).count == names.count && zip(names, SpeechLanguage.codes).allSatisfy { $0 != $1 })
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
        #expect(AppContextResolver.isExcluded(bundleID: "org.keepassxc.keepassxc", userExcluded: []) == true)
        #expect(AppContextResolver.isExcluded(bundleID: "com.markmcguill.strongbox", userExcluded: []) == true)
        #expect(AppContextResolver.isExcluded(bundleID: "com.bank.app", userExcluded: ["com.bank.app"]) == true)
        #expect(AppContextResolver.isExcluded(bundleID: "com.apple.Notes", userExcluded: []) == false)
        #expect(AppContextResolver.isExcluded(bundleID: nil, userExcluded: ["com.bank.app"]) == false)
    }

    @Test("Screen context is JSON-isolated in user payload, capped to 1500 chars, and opt-in only")
    func screenContextOptInAndIsolation() async throws {
        struct MockSTT: STTProvider {
            func transcribe(audio: AudioCaptureResult, languages: [String], hintPrompt: String?) async throws -> String {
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

    @Test("DictationProcessor strips screenContext & selectedText for excluded apps and respects custom .raw rules")
    func excludedAppDefenseInDepthAndCustomRaw() async throws {
        struct MockSTT: STTProvider {
            let text: String
            func transcribe(audio: AudioCaptureResult, languages: [String], hintPrompt: String?) async throws -> String { text }
        }
        final class CapturingLLM: LLMProvider, @unchecked Sendable {
            var lastPrompt: PromptPair?
            func complete(prompt: PromptPair) async throws -> String {
                lastPrompt = prompt
                return "Clean output"
            }
        }

        let processor = DictationProcessor()
        let audio = AudioCaptureResult(samples: [0, 1], durationSeconds: 1.0)

        // 1. Excluded app (1Password) NEVER forwards screenContext even when includeScreenContext == true
        let llm = CapturingLLM()
        let settings = OrraSettings(style: .clean, includeScreenContext: true, excludedBundleIDs: ["com.bank.app"])
        let excludedCtx = DictationContext(
            appName: "1Password",
            bundleID: "com.1password.1password",
            selectedText: "SUPER_SECRET_PASSWORD",
            screenContext: "Vault: Master Password"
        )
        _ = try await processor.process(
            audio: audio,
            settings: settings,
            stt: MockSTT(text: "hello world"),
            resolveLLM: { llm },
            context: excludedCtx
        )
        let sentJSON = try JSONSerialization.jsonObject(with: Data(llm.lastPrompt!.user.utf8)) as? [String: Any]
        #expect(sentJSON?["screen_context"] == nil)

        // 1b. Excluded app (1Password) also strips selected_text in Command Mode
        let cmdLLM = CapturingLLM()
        _ = try await processor.process(
            audio: audio,
            settings: settings,
            stt: MockSTT(text: "Hey Orra, rewrite this"),
            resolveLLM: { cmdLLM },
            context: excludedCtx
        )
        let cmdJSON = try JSONSerialization.jsonObject(with: Data(cmdLLM.lastPrompt!.user.utf8)) as? [String: Any]
        #expect(cmdJSON?["selected_text"] == nil)

        // 2. Custom `.raw` rule skips LLM completely
        let rawRuleSettings = OrraSettings(
            style: .clean,
            appAwareStylesEnabled: true,
            appStyleRules: [AppStyleRule(appIdentifier: "Terminal", style: .raw)]
        )
        let rawRes = try await processor.process(
            audio: audio,
            settings: rawRuleSettings,
            stt: MockSTT(text: "Hey Orra git status"),
            resolveLLM: { throw OrraError.missingAPIKey("ShouldNotBeCalled") },
            context: DictationContext(appName: "Terminal", bundleID: "com.apple.Terminal")
        )
        #expect(rawRes.finalText == "Hey Orra git status")
        #expect(rawRes.wasCommandMode == false)
    }

    @Test("AudioRecorder.selectInputDevice avoids Bluetooth HFP and falls back cleanly on desktop Macs")
    func airPodsHFPSelection() {
        let airpods = AudioInputDevice(id: "bt-airpods", name: "AirPods Pro", deviceID: 10, isBuiltIn: false, isBluetooth: true)
        let builtIn = AudioInputDevice(id: "mac-mic", name: "MacBook Pro Microphone", deviceID: 20, isBuiltIn: true, isBluetooth: false)
        let usbMic = AudioInputDevice(id: "usb-shure", name: "Shure MV7", deviceID: 30, isBuiltIn: false, isBluetooth: false)

        // Default is AirPods + avoidBluetoothHFP=true -> selects Built-in mic
        #expect(AudioRecorder.selectInputDevice(
            devices: [airpods, builtIn],
            defaultID: 10,
            preferredUID: "",
            avoidBluetoothHFP: true
        ) == 20)

        // Desktop Mac (no built-in mic) + default is AirPods -> falls back to wired USB mic
        #expect(AudioRecorder.selectInputDevice(
            devices: [airpods, usbMic],
            defaultID: 10,
            preferredUID: "",
            avoidBluetoothHFP: true
        ) == 30)

        // Explicit preferredUID wins even when avoidBluetoothHFP=true
        #expect(AudioRecorder.selectInputDevice(
            devices: [airpods, builtIn],
            defaultID: 20,
            preferredUID: "bt-airpods",
            avoidBluetoothHFP: true
        ) == 10)

        // avoidBluetoothHFP=false keeps system default (nil override)
        #expect(AudioRecorder.selectInputDevice(
            devices: [airpods, builtIn],
            defaultID: 10,
            preferredUID: "",
            avoidBluetoothHFP: false
        ) == nil)
    }
}
