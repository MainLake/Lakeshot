@testable import CaptureEngine
import CoreGraphics
import Testing

struct WindowGeometryTests {
    let primary = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: 800), scale: 2)
    let left = CaptureDisplay(id: 2, frame: CGRect(x: -900, y: -200, width: 900, height: 700), scale: 1)

    @Test func largestIntersectionSelectsScale() {
        let window = CGRect(x: -160, y: 50, width: 200, height: 200)
        #expect(CaptureDisplay.owner(of: window, in: [primary, left])?.scale == 1)
        #expect(CaptureDisplay.owner(of: window.offsetBy(dx: 140, dy: 0), in: [left, primary])?.scale == 2)
        #expect(CaptureDisplay.owner(of: window.offsetBy(dx: 2000, dy: 0), in: [primary, left]) == nil)
    }

    @Test func mixedDisplaysPreserveOffsetsAndFlipOnlyDestination() throws {
        let windows = [CGRect(x: -300, y: -100, width: 100, height: 100),
                       CGRect(x: 100, y: 200, width: 200, height: 200)]
        let plan = try #require(WindowComposition(windows: windows, displays: [primary, left], padding: 0))
        #expect(plan.scale == 2)
        #expect(plan.size == CGSize(width: 1200, height: 1000))
        #expect(plan.tiles[0].destination == CGRect(x: 800, y: 0, width: 400, height: 400))
        #expect(plan.tiles[1].source == CGRect(x: 600, y: 100, width: 100, height: 100))
        #expect(plan.tiles[1].destination == CGRect(x: 0, y: 800, width: 200, height: 200))
    }

    @Test func secondaryOnlyClipsShadowToDisplay() throws {
        let window = CGRect(x: -900, y: -200, width: 200, height: 100)
        let plan = try #require(WindowComposition(windows: [window], displays: [primary, left], padding: 36))
        #expect(plan.scale == 1)
        #expect(plan.tiles.count == 1)
        #expect(plan.tiles.first?.source == CGRect(x: 0, y: 0, width: 236, height: 136))
    }
}
