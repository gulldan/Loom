#if os(Linux) || os(Windows)
@testable import LoomDesktop
import CLoomHost
import LoomCompiler
import LoomCore
import LoomNavigation
import LoomUI
import XCTest

final class HostedTabGroupTests: XCTestCase {
    private let size = CGSize(width: 440, height: 100)
    private var saved = (LoomTabGroup.lensEnabled, LoomTabGroup.reduceMotion, LoomTabGroup.now, LoomTabGroup.eventTime)
    private var time = 10.0
    private var events: [String] = []

    private static let bar = """
    meta tabGroup = "tabs"
    meta tabGroupState = "group"
    state tabs = ["a", "b", "c", "d"]
    state group = ["selected": 0, "reorder": true, "hidden": false]
    on tabPreview(index, animated) { emit("preview", index) }
    on tabSelect(index, dragged) {
        group = [...group, "selected": index]
        if dragged { emit("drop", index) } else { emit("select", index) }
    }
    on tabRepeat(index) { emit("repeat", index) }
    on tabReorder(from, to) { emit("reorder", from, to) }
    ZStack(alignment: .topLeading) {
        ZStack(alignment: .topLeading) {
            for i in range(count(tabs)) key tabs[i] {
                Rect().frame(width: 98, height: 40).margin(leading: 4 + i * 98, top: 4).id("tabs.item." + tabs[i])
                    .onMenu { emit("menu", tabs[i]) }
                    .onTap { group = [...group, "selected": i] }
                    .accessibility(tabs[i], role: "radioButton", value: i == group.selected)
            }
        }.id("tabs").frame(width: 400, height: 48).margin(leading: 20, top: 10)
    }.fillWidth().fillHeight()
    """

    override func setUp() {
        super.setUp()
        saved = (LoomTabGroup.lensEnabled, LoomTabGroup.reduceMotion, LoomTabGroup.now, LoomTabGroup.eventTime)
        DesktopStage.install()
        Screen.isWindowActive = { true }
        LoomHostMotion.now = { [unowned self] in time }
        LoomTabGroup.now = { [unowned self] in time }
        LoomTabGroup.lensEnabled = { false }
        LoomTabGroup.install()
        (time, events) = (10, [])
    }

    override func tearDown() {
        (LoomTabGroup.lensEnabled, LoomTabGroup.reduceMotion, LoomTabGroup.now, LoomTabGroup.eventTime) = saved
        (Desktop.layers, Desktop.screen, Desktop.back, Desktop.stage, Desktop.ahead) = ([], nil, nil, nil, 0)
        LoomView.makeSurface = nil
        Screen.isWindowActive = loom_host_active
        LoomHostMotion.now = { LoomHostClock.now }
        LoomHostMotion.onNeedsFrame = nil
        super.tearDown()
    }

    private struct Hosted {
        let stage: DesktopStage
        let view: LoomView
        let screen: Screen
    }

    private func open() throws -> Hosted {
        let window = LoomViewWindow(size: size)
        let view = LoomView(document: try LoomCompiler.compile(Self.bar), context: LoomUIContext(theme: .light, localize: { $0 }), frame: window.root.bounds, trust: .app)
        view.onEmit = { [unowned self] name, arguments in events.append(name + arguments.map { $0.asString ?? "\($0.asInt ?? -9)" }.joined()) }
        window.root.addSubview(view)
        let hosted = Hosted(stage: try DesktopStage(window, title: "Tabs"), view: view, screen: try XCTUnwrap(view.surface as? Screen))
        hosted.stage.show()
        for clock in [hosted.screen.clock, hosted.stage.screen.clock] { clock.uptime = { 0 } }
        show(after: 0)
        return hosted
    }

    private func show(after pause: Double) {
        time += pause
        frame(Float(size.width), Float(size.height), 1, time)
    }

    private func press(_ p: CGPoint, button: UInt32 = 0) { mouse(1, Float(p.x), Float(p.y), button, 1, 0) }
    private func drag(_ p: CGPoint) { mouse(0, Float(p.x), Float(p.y), 1, 0, 0) }
    private func release(_ p: CGPoint, button: UInt32 = 0) { mouse(2, Float(p.x), Float(p.y), button, 1, 0) }

    private func type(_ name: String) throws { key(0, UInt32(try XCTUnwrap(Screen.keys.firstIndex(of: name))), 0) }

    private func marker(_ hosted: Hosted) throws -> CGRect { try XCTUnwrap(hosted.screen.painter.tabs).marker(at: hosted.screen.clock.now).frame }
    private func slot(_ index: Int) -> CGRect { CGRect(x: 4 + 98 * index, y: 4, width: 98, height: 40) }
    private func item(_ index: Int, _ shift: Int = 0) -> CGPoint { CGPoint(x: 20 + 4 + 98 * index + 49 + shift, y: 34) }

    private func takeEvents() -> [String] {
        defer { events = [] }
        return events
    }

    func testAPressSelectsATabAndASecondOneRepeatsIt() throws {
        let hosted = try open()
        for expected in ["select2", "repeat2"] {
            press(item(2))
            release(item(2))
            XCTAssertEqual(takeEvents(), ["preview2", expected, "preview-1"])
            show(after: 1)
            XCTAssertEqual(try marker(hosted), slot(2))
        }
        press(CGPoint(x: 200, y: 90))
        XCTAssertEqual(takeEvents(), [])
    }

    func testAQuickDragSelectsTheTabWhereItEnds() throws {
        let hosted = try open()
        press(item(0))
        show(after: 0.1)
        drag(item(1, 60))
        show(after: 0.1)
        drag(item(3))
        release(item(3))
        XCTAssertEqual(takeEvents(), ["preview0", "preview2", "preview3", "drop3", "preview-1"])
        show(after: 1)
        XCTAssertEqual(try marker(hosted), slot(3))
    }

    func testAHeldTabMovesToItsNewPlace() throws {
        let hosted = try open()
        press(item(0))
        show(after: 0.3)
        drag(item(1))
        show(after: 0.3)
        XCTAssertEqual(hosted.screen.painter.tabs?.isReordering, true)
        drag(item(2))
        release(item(2))
        XCTAssertEqual(takeEvents(), ["preview0", "preview-1", "reorder02"])
    }

    func testEscapeLeavesTheTabWhereItWas() throws {
        let hosted = try open()
        press(item(0))
        drag(item(2))
        try type("escape")
        release(item(2))
        XCTAssertEqual(takeEvents(), ["preview0", "preview2", "preview-1"])
        show(after: 1)
        XCTAssertEqual(try marker(hosted), slot(0))
    }

    func testARightClickOpensTheMenuOfItsTabAndSelectsNothing() throws {
        let hosted = try open()
        press(item(1), button: 1)
        release(item(1), button: 1)
        XCTAssertEqual(takeEvents(), ["menub"])
        XCTAssertEqual(try marker(hosted), slot(0))
    }

    func testTheKeyboardAndTheAppMoveTheMarker() throws {
        let hosted = try open()
        try type("tab")
        try type("tab")
        try type("space")
        show(after: 0)
        show(after: 0.1)
        XCTAssertGreaterThan(try marker(hosted).minX, slot(0).minX)
        XCTAssertLessThan(try marker(hosted).minX, slot(1).minX)
        show(after: 1)
        XCTAssertEqual(try marker(hosted), slot(1))
        hosted.view.runtime.set("group", .record(["selected": .int(3), "reorder": .bool(true), "hidden": .bool(false)]))
        show(after: 0)
        show(after: 1)
        XCTAssertEqual(try marker(hosted), slot(3))
        XCTAssertEqual(takeEvents(), [])
    }
}
#endif
