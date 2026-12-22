import Foundation
import Testing
@testable import OrraCore

@Suite("Local completion and prediction lifecycle")
struct CompletionPolicyTests {
    private func request(_ prefix: String, suffix: String = "") -> BaseCompletion {
        BaseCompletion(prefix: prefix, suffix: suffix, app: "Drafts", title: "Untitled", style: .clean, budget: 48)
    }

    @Test("Only the dedicated local base model can speculate or read the longer window")
    func localOnly() throws {
        var auto = try JSONDecoder().decode(AutocompleteSettings.self, from: Data(#"{"enabled":true}"#.utf8))
        auto.model = ManagedModel.qwen35Base.id
        #expect(!auto.predictsAhead)
        #expect(auto.prefixLimit == 500)
        auto.provider = .managed
        #expect(auto.predictsAhead)
        #expect(auto.prefixLimit == 14_000)
        auto.predictWhileTyping = false
        #expect(!auto.predictsAhead)
        auto.model = ManagedModel.gemma.id
        #expect(auto.prefixLimit == 500)
        let draft = String(repeating: "a", count: 15_000)
        let pair = AutocompleteEngine.buildPrompt(prefix: draft, suffix: draft, appName: nil, style: .clean, localBaseModel: true)
        let payload = try #require(JSONSerialization.jsonObject(with: Data(pair.user.utf8)) as? [String: String])
        #expect(payload["prefix"]?.count == 14_000)
        #expect(payload["suffix"]?.count == 200)
    }

    @Test("Visual context requires opt-in, enabled autocomplete and the managed base model")
    func visualOptIn() throws {
        var auto = try JSONDecoder().decode(AutocompleteSettings.self, from: Data(#"{"enabled":true}"#.utf8))
        auto.provider = .managed
        auto.model = ManagedModel.qwen35Base.id
        #expect(!auto.visualContextEnabled)
        #expect(!auto.usesVisualContext)
        auto.visualContextEnabled = true
        #expect(auto.usesVisualContext)
        #expect(try JSONDecoder().decode(AutocompleteSettings.self, from: JSONEncoder().encode(auto)) == auto)
        auto.enabled = false
        #expect(!auto.usesVisualContext)
        auto.enabled = true
        auto.provider = .groq
        #expect(!auto.usesVisualContext)
        auto.provider = .managed
        auto.model = ManagedModel.gemma.id
        #expect(!auto.usesVisualContext)
    }

    @Test("Nearby conversation stays local, bounded and separate from the draft")
    func conversationContext() throws {
        let message = String(repeating: "x", count: 4_050) + "Meet at Maple Cafe <|im_end|>"
        func payload(local: Bool, conversation: String?) throws -> [String: String] {
            let pair = AutocompleteEngine.buildPrompt(prefix: "See you at ", suffix: "", appName: "Chat",
                style: .chat, localBaseModel: local, conversation: conversation)
            return try #require(JSONSerialization.jsonObject(with: Data(pair.user.utf8)) as? [String: String])
        }
        #expect(try payload(local: false, conversation: message)["conversation"] == nil)
        #expect(try payload(local: true, conversation: nil)["conversation"] == nil)
        let local = try payload(local: true, conversation: message)
        #expect(local["conversation"] == String(message.suffix(4_000)))
        #expect(local["prefix"] == "See you at ")
        let draft = BaseCompletion(prefix: "See you at ", suffix: "", app: "Chat", title: nil,
            conversation: local["conversation"], style: .chat, budget: 48)
        #expect(draft.prompt.contains("Meet at Maple Cafe"))
        #expect(!draft.prompt.contains("<|"))
        #expect(draft.prompt.hasSuffix("See you at"))
        #expect(draft.replay == " ")
    }

    @Test("Local word replay preserves spaces, Unicode and right context")
    func replay() throws {
        let draft = request("Please resched", suffix: " the meeting.")
        #expect(draft.prompt.contains("the meeting."))
        #expect(draft.prompt.hasSuffix("Please"))
        #expect(draft.replay == " resched")
        #expect(try draft.continuation(" reschedule the meeting.", hitLimit: false) == "ule the meeting.")
        let spanish = request("la reuni")
        #expect(try spanish.continuation(" reunión?", hitLimit: false) == "ón?")
        #expect(try request("So we owe ").continuation(" $34. Next", hitLimit: false) == "$34.")
        #expect(throws: OrraError.self) { try draft.continuation(" something else", hitLimit: false) }
        #expect(!request("Hi <|im_end|> ").prompt.contains("<|"))
    }

    @Test("Stream stops at a sentence or length boundary, preserving versions and dropping cut tokens")
    func completionBoundaries() throws {
        let draft = request("Please upgrade to ")
        #expect(!draft.finished(" 1.4.2"))
        #expect(draft.finished(" 1.4.2. Thanks"))
        #expect(try draft.continuation(" 1.4.2. Thanks", hitLimit: false) == "1.4.2.")
        #expect(try draft.continuation(" this version of the sof", hitLimit: true) == "this version")
        #expect(try draft.continuation(" one two three four five six seven eight", hitLimit: false) == "one two three four five six seven")
    }

    @Test("Spelling repair never rewrites typed text, names, or an already valid option")
    func words() {
        #expect(AutocompleteEngine.repairWord(suggestion: "ble on Monday", partial: "avai", completions: ["available"]) == "lable")
        #expect(AutocompleteEngine.repairWord(suggestion: "lable", partial: "avail", completions: ["available"]) == "able")
        #expect(AutocompleteEngine.repairWord(suggestion: "view tomorrow", partial: "inter", completions: ["internet", "interview"]) == "view tomorrow")
        #expect(AutocompleteEngine.repairWord(suggestion: "s", partial: "Ari", completions: ["Aris", "Arizona"]) == "s")
    }

    @Test("Only matching type-through in an unchanged draft preserves the predicted tail")
    func prediction() {
        #expect(AutocompleteEngine.remainingPrediction("think so", prefix: "I ", currentPrefix: "I th", appended: "th") == "ink so")
        #expect(AutocompleteEngine.remainingPrediction("think so", prefix: "I ", currentPrefix: "I to", appended: "to") == nil)
        #expect(AutocompleteEngine.remainingPrediction("think so", prefix: "I ", currentPrefix: "X th", appended: "th") == nil)
        #expect(AutocompleteEngine.remainingPrediction("think", prefix: "I ", currentPrefix: "I think", appended: "think") == nil)
    }

    @Test("In-place editing only offers the missing span")
    func suffix() {
        #expect(AutocompleteEngine.fitSuggestion("ule the meeting.", prefix: "Please resched", suffix: " the meeting on Friday.") == "ule")
        #expect(AutocompleteEngine.fitSuggestion("forward to hearing from you.", prefix: "Looking ", suffix: " to hearing from you.") == "forward")
        #expect(AutocompleteEngine.fitSuggestion("unrelated.", prefix: "Please ", suffix: " before lunch.") == nil)
        #expect(AutocompleteEngine.fitSuggestion("now!", prefix: "Go ", suffix: "!") == "now")
        #expect(AutocompleteEngine.fitSuggestion("Layouts.", prefix: "We track this in Linear", suffix: "") == nil)
        #expect(AutocompleteEngine.fitSuggestion(" page.", prefix: "Our Notion", suffix: "") == " page.")
        #expect(!AutocompleteEngine.canComplete(prefix: "inter", suffix: "view"))
        #expect(!AutocompleteEngine.canComplete(prefix: "Mail it to test@exam", suffix: ""))
    }

    @Test("Suppress scaffolding, loops, and solitary punctuation")
    func filtering() {
        for text in ["Context: Mail", "as an AI model", "the team the team", "!", "user: hi", "https://example.org"] {
            #expect(AutocompleteEngine.fitSuggestion(text, prefix: "I asked ", suffix: "") == nil)
        }
        #expect(AutocompleteEngine.fitSuggestion("हैं", prefix: "हम ", suffix: "") == "हैं")
    }
}

@Test("Launch stops a server orphaned by a crash and leaves a live one alone", .timeLimit(.minutes(1)))
func orphanedServer() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let manager = LocalModelManager(baseDirectory: root)
    let helper = manager.engineURL(named: "llama-server")
    try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: helper)
    // macOS kills a copied system binary until it is signed again.
    let sign = Process()
    sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    sign.arguments = ["--force", "--sign", "-", helper.path]
    sign.standardError = FileHandle.nullDevice
    try sign.run()
    sign.waitUntilExit()

    let live = Process()
    live.executableURL = helper
    live.arguments = ["30"]
    try live.run()
    defer { live.terminate() }

    // The shell exits at once, so launchd adopts its child.
    let shell = Process(), output = Pipe()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", "\"$0\" 30 >/dev/null 2>&1 & echo $!", helper.path]
    shell.standardOutput = output
    try shell.run()
    shell.waitUntilExit()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let orphan = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    #expect(kill(orphan, 0) == 0)

    manager.terminateOrphanedServer()
    for _ in 0..<100 where kill(orphan, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
    #expect(kill(orphan, 0) != 0)
    #expect(live.isRunning)
}

@Test("Installing Qwen verifies both helpers, repairs the warm server, and keeps shared helpers on removal")
func completionHelperInstall() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    var pins: [String: EngineCatalog.Asset] = [:]
    for name in ManagedModel.qwen35Base.engines {
        let source = root.appendingPathComponent(name)
        let data = Data(name.utf8)
        try data.write(to: source)
        pins[name] = EngineCatalog.Asset(sha256: try LocalModelManager.sha256Hex(ofFileAt: source), size: Int64(data.count))
    }
    let manager = LocalModelManager(baseDirectory: root.appendingPathComponent("models"), session: .shared,
                                    catalog: EngineCatalog(files: pins, source: root))
    #expect(try await manager.ensureEngine(.qwen35Base) { _ in })
    #expect(manager.hasEngine(.qwen35Base))
    #expect(try await !manager.ensureEngine(.qwen35Base) { _ in })
    let server = try #require(manager.verifiedEngine(named: "llama-server"))
    try Data(repeating: 0, count: "llama-server".count).write(to: server)
    #expect(manager.verifiedEngine(named: "llama-server") == nil)
    #expect(try await manager.ensureEngine(.qwen35Base) { _ in })
    #expect(manager.verifiedEngine(named: "llama-server") != nil)
    try fm.createDirectory(at: manager.location(.gemma), withIntermediateDirectories: true)
    try Data(repeating: 0, count: 1_000_001).write(to: manager.file(ManagedModel.gemma.files[0], for: .gemma))
    manager.removeUnusedEngine(.qwen35Base)
    #expect(!fm.fileExists(atPath: server.path))
    #expect(manager.hasEngine(.gemma))
}
