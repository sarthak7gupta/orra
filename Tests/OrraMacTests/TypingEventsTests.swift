import Carbon.HIToolbox
import CoreGraphics
import XCTest
@testable import OrraMac

final class TypingEventsTests: XCTestCase {
    private func typed(_ events: [CGEvent]) -> String {
        var out = ""
        for event in events where event.type == .keyDown {
            if event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Return) {
                XCTAssertTrue(event.flags.contains(.maskShift))
                out += "\n"
                continue
            }
            var length = 0
            var units = [UniChar](repeating: 0, count: 32)
            event.keyboardGetUnicodeString(maxStringLength: 32, actualStringLength: &length, unicodeString: &units)
            XCTAssertLessThanOrEqual(length, 20)
            out += String(utf16CodeUnits: units, count: length)
        }
        return out
    }

    func testTypesWholeTextWithoutSplittingCharacters() throws {
        let text = "Hello, world! This sentence is longer than twenty units 👩‍👩‍👧 café.\nSecond line"
        let events = try XCTUnwrap(AccessibilityBridge.typingEvents(for: text))
        XCTAssertEqual(typed(events), text)
        XCTAssertTrue(events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == AccessibilityBridge.syntheticEventTag })
    }
}
