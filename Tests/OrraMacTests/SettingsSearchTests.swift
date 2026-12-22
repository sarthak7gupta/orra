import Foundation
import Testing
@testable import OrraMac

@Test("Settings search finds settings by name and keyword, and every result has a section to scroll to")
func settingsSearch() throws {
    #expect(SettingsEntry.matching("  ").isEmpty)
    #expect(SettingsEntry.matching("zzz").isEmpty)
    #expect(SettingsEntry.matching("talk key").first?.title == "Talk Key")
    #expect(SettingsEntry.matching("ollama").contains { $0.title == "Your own models" })
    #expect(Set(SettingsEntry.all.map(\.id)).count == SettingsEntry.all.count)

    // A renamed section would silently stop the page from scrolling.
    let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/OrraMac/UI")
    let source = try ["DashboardView", "LocalModelsTab"]
        .map { try String(contentsOf: ui.appendingPathComponent("\($0).swift"), encoding: .utf8) }.joined()
    for section in Set(SettingsEntry.all.compactMap(\.section)) {
        #expect(["Section(\"", "Box(\"", "anchor: \""].contains { source.contains($0 + section + "\"") }, "\(section)")
    }
}
