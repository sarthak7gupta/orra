import CoreGraphics
@testable import OrraMac
import Testing

@Test("Screen text is only ever read from above the field, inside its own window")
func visualContextRegion() throws {
    let window = CGRect(x: 100, y: 50, width: 1200, height: 1400)
    let field = CGRect(x: 400, y: 1300, width: 800, height: 100)
    let region = try #require(VisualContext.region(window: window, field: field))
    #expect(CGRect(origin: .zero, size: window.size).contains(region))
    #expect(region.maxY < field.minY - window.minY)
    #expect(region.minX == 300 && region.width == field.width && region.height == 800)

    // A field that reaches outside the window, or has no room above it, is never captured.
    #expect(VisualContext.region(window: window, field: field.offsetBy(dx: 500, dy: 0)) == nil)
    #expect(VisualContext.region(window: window, field: CGRect(x: 400, y: 90, width: 800, height: 100)) == nil)
}
