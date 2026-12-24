import AppKit
import OrraCore
import SwiftUI
import Testing
@testable import OrraMac

@MainActor
@Test("The recording card fits its panel for every talk key and style, and starts flat")
func recordingCard() {
    let model = FloatingPillModel()
    let panel = FloatingPillController.listeningSize
    for key in TalkTriggerKey.allCases {
        for style in DictationStyle.allCases.map(\.displayName) {
            for handsFree in [true, false] {
                model.state = .listening(handsFree: handsFree, stopKeyLabel: key.shortName, style: style, needsProvider: true)
                let size = NSHostingView(rootView: FloatingPillView(model: model)).fittingSize
                #expect(size.width <= panel.width && size.height <= panel.height, "\(key) \(style) \(size)")
            }
        }
    }

    model.updateLevel(4)
    #expect(model.levels.last == 1)
    #expect(model.levels.count == 70)
    model.clearLevels()
    #expect(model.levels.allSatisfy { $0 == 0 })
}
