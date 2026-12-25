import Foundation
import LoomCore
import LoomNavigation
import LoomUI
import XCTest

final class PortableTabGroupTests: XCTestCase {
    private var saved = (LoomTabGroup.lensEnabled, LoomTabGroup.reduceMotion, LoomTabGroup.now, LoomTabGroup.eventTime)

    override func setUp() { saved = (LoomTabGroup.lensEnabled, LoomTabGroup.reduceMotion, LoomTabGroup.now, LoomTabGroup.eventTime) }
    override func tearDown() { (LoomTabGroup.lensEnabled, LoomTabGroup.reduceMotion, LoomTabGroup.now, LoomTabGroup.eventTime) = saved }

    private enum System {
        static var liquidGlass = true
        static var reduceTransparency = false
    }

    func testAnAppChoosesTheLensWithTheSameLinesOnEverySystem() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("the app has no glass here") }
        LoomTabGroup.install()
        LoomTabGroup.lensEnabled = {
            guard #available(macOS 26.0, *) else { return false }
            return System.liquidGlass && !System.reduceTransparency
        }
        defer { (System.liquidGlass, System.reduceTransparency) = (true, false) }
        XCTAssertTrue(LoomTabGroup.lensEnabled())
        System.reduceTransparency = true
        XCTAssertFalse(LoomTabGroup.lensEnabled())
        (System.liquidGlass, System.reduceTransparency) = (false, false)
        XCTAssertFalse(LoomTabGroup.lensEnabled())
    }

    func testTheClockIsTheUptimeThatStampsEvents() {
        let before = LoomHostClock.now, now = LoomTabGroup.now()
        XCTAssertLessThanOrEqual(before, now)
        XCTAssertLessThanOrEqual(now, LoomHostClock.now)
        #if os(macOS)
        XCTAssertEqual(now, ProcessInfo.processInfo.systemUptime, accuracy: 5)
        #endif
    }

    #if LOOM_PORTABLE
    func testTheLensAndTheMotionFollowTheSystemUntilTheAppAnswers() {
        let input = LoomPortableInput.shared, known = (input.reducesTransparency, input.reducesMotion)
        defer { (input.reducesTransparency, input.reducesMotion) = known }
        for reduced in [false, true] {
            (input.reducesTransparency, input.reducesMotion) = (reduced, false)
            XCTAssertEqual(LoomTabGroup.lensEnabled(), !reduced)
            XCTAssertFalse(LoomTabGroup.reduceMotion())
            (input.reducesTransparency, input.reducesMotion) = (false, reduced)
            XCTAssertTrue(LoomTabGroup.lensEnabled())
            XCTAssertEqual(LoomTabGroup.reduceMotion(), reduced)
        }
    }

    func testADragIsTimedByTheEventThatMovesIt() {
        let window = LoomViewWindow(size: CGSize(width: 100, height: 100)), drag = InputEventStub(at: 42)
        drag.eventKind = .primaryDragged
        var times: [TimeInterval] = []
        let monitor = LoomView.input.monitor([.primaryDragged]) { _ in
            times.append(LoomTabGroup.eventTime())
            return false
        }
        defer { monitor.cancel() }
        _ = window.send(drag)
        drag.timestamp = 43
        _ = window.send(drag)
        XCTAssertEqual(times, [42, 43])
    }
    #endif
}
