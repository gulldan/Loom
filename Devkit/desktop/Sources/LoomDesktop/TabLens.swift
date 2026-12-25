import CLoomHost
import Foundation
import LoomCore
import LoomGeometry

struct TabLens {
    struct Look {
        let frame: CGRect
        let size: CGSize
        let optics: Double
        let lift: Double
        let moves: Bool

        var isRaised: Bool { optics > 0.001 }
        var magnification: Double { 1 + 0.16 * lift }
    }

    private var springs = LoomGlassLensSprings(followsTabs: true)
    private var flex = GlassLensFlex()
    private var goal: (frame: CGRect, progress: Double)?

    mutating func aim(_ frame: CGRect, progress: Double, animated: Bool, at time: Double) {
        if let goal, goal == (frame, progress) { return }
        goal = (frame, progress)
        guard animated, springs.isPlaced else {
            springs.place(frame, progress: progress)
            return flex.reset()
        }
        springs.move(to: frame, progress: progress, receipt: time)
    }

    mutating func look(at time: Double) -> Look {
        springs.start(until: time)
        let plain = springs.frame(at: time, grid: nil), lift = springs.progress(at: time, grid: nil), goal = springs.goal, shown = flex.apply(to: plain, at: time)
        flex.follow(Double(shown.midX), from: Double(goal.midX), size: goal.size, lifted: lift > 0.001, at: time, period: 1.0 / 60)
        return Look(frame: shown, size: plain.size, optics: springs.optics(at: time, grid: nil), lift: lift, moves: !springs.isSettled(at: time) || !flex.isSettled(at: time))
    }
}

extension GlassRenderer {
    enum TabLayer: Int {
        case highlight = -1, glass = -2, bend = -3, bendAgain = -4, edge = -5, picked = -6
    }

    func tabs(_ element: Element, _ layer: TabLayer, _ look: TabLens.Look, on place: Affine, bar: CGRect, opacity: Double = 1, zoom: Double, dark: Bool) -> Bool {
        let rect = place.bounds(look.frame), bar = place.bounds(bar)
        var numbers = [zoom, Double(look.size.width), Double(look.size.height), look.optics, look.lift, opacity, dark ? 1 : 0]
        for part in [rect, bar] { numbers += [Double(part.minX), Double(part.minY), Double(part.width), Double(part.height)] }
        let key = GlassKey(numbers: numbers, text: [])
        return draw(GlassCacheID(element: ObjectIdentifier(element), part: layer.rawValue), key) {
            let tabs = GlassTabLens(rect: rect, size: look.size, optics: look.optics, progress: look.lift)
            let frame = GlassProgramTabs(tabs: tabs, dark: dark, canvas: Self.canvas(zoom), scale: GlassHost.scale * zoom)
            guard let plan = frame.plan(bar: bar, gamma: Self.gamma) else { return rect.intersects(Self.visible(zoom)) ? nil : [] }
            return Self.program(plan) {
                switch layer {
                case .highlight: $0.tabHighlight(frame, opacity: opacity, gamma: Self.gamma)
                case .glass: $0.tabGlass(frame, plan: plan)
                case .bend: $0.tabIcons(frame, bend: 0, plan: plan)
                case .bendAgain: $0.tabIcons(frame, bend: 1, plan: plan)
                case .edge: $0.tabEdge(frame, plan: plan)
                case .picked: $0.tabGlass(frame, plan: plan) && $0.tabEdge(frame, plan: plan)
                }
            }
        }
    }
}

extension Painter {
    func stretch(_ bar: Element, from start: CGPoint, to point: CGPoint, follows: Bool = true) {
        guard GlassLook.isGlass(bar.style.backdrop) else { return }
        let size = bar.layerFrame.size, id = ObjectIdentifier(bar)
        if follows {
            let stretch = LoomGlassTouchPlan.barStretch(size: size, start: start, point: point)
            var pose = LoomTransform3D.identity
            (pose.m11, pose.m22, pose.m41, pose.m42) = (CGFloat(stretch.scaleX), CGFloat(stretch.scaleY), CGFloat(stretch.tx), CGFloat(stretch.ty))
            setExternalGlassPress(bar, to: pose, timing: LoomGlassPressSpringParameters.barLiftOn.curve)
        }
        if let held = swells[id], held.element === bar, held.press.pressed {
            held.press.drag(to: point, time: GlassClock.now())
        } else {
            swells[id] = PressGlass(bar, at: point, press: LoomGlassTouchPlan.barGlow(height: Double(size.height)))
        }
    }

    func relax(_ bar: Element, animated: Bool) {
        setExternalGlassPress(bar, to: .identity, timing: animated ? LoomGlassPressSpringParameters.barLiftOff.curve : nil)
        if let held = swells[ObjectIdentifier(bar)], held.element === bar { held.press.endPress(at: held.press.pointer, time: GlassClock.now()) }
    }

    func drawTabs(_ tabs: TabGroup, _ e: Element, _ c: Canvas, _ visible: Area) {
        guard !tabs.isEmpty, let group = tabs.group, let look = tabs.look(at: time) else { return drawOnce(e, c, visible) }
        let shown = tabs.marker(at: time).pill, bar = e === group ? nil : glassLook(group), dark = bar?.dark ?? palette.isDark
        if look.moves { again(Self.glassFrame) }
        let zoom = c.alpha > 0.999 ? c.place.zoom : nil, place = zoom.map(c.place.unzoomed) ?? Affine()
        func glass(_ layer: GlassRenderer.TabLayer, _ look: TabLens.Look) -> Bool {
            guard let zoom else { return false }
            return self.glass.tabs(e, layer, look, on: place, bar: tabs.bar, opacity: shown, zoom: zoom, dark: dark)
        }
        func pill() { fillPill(look.frame, opacity: shown, c) }
        defer {
            if let picked = tabs.pickedLook(at: time) {
                if picked.moves { again(Self.glassFrame) }
                _ = glass(.picked, picked)
            }
        }
        if e === group {
            if shown < 1 || zoom.map({ self.glass.lens(e, rect: place.bounds(look.frame), zoom: $0, progress: look.optics, dark: dark) }) != true { pill() }
            return drawOnce(e, c, visible)
        }
        guard look.isRaised else {
            if bar == nil || !glass(.highlight, look) { pill() }
            guard bar != nil, let inks = tabs.inks else { return drawOnce(e, c, visible) }
            guard tabs.showsLens else { return drawItems(tabs, e, c, visible, inks.neutral) }
            drawItems(tabs, e, c, visible, inks.neutral, outside: look.frame)
            return drawItems(tabs, e, c, visible, inks.selected, inside: look.frame)
        }
        drawItems(tabs, e, c, visible, tabs.inks?.neutral, outside: look.frame)
        guard glass(.glass, look) else {
            pill()
            return drawItems(tabs, e, c, visible, tabs.inks?.selected, inside: look.frame)
        }
        let bent = c.grouped(c.t.area(look.frame), clears: true) {
            drawItems(tabs, e, c, visible, tabs.inks?.selected, inside: look.frame, magnified: look.magnification)
            _ = glass(.bend, look)
            c.shade(look)
            _ = glass(.bendAgain, look)
            return c.finish(.over)
        }
        if !bent { drawItems(tabs, e, c, visible, tabs.inks?.selected, inside: look.frame, magnified: look.magnification) }
        _ = glass(.edge, look)
    }

    func fillPill(_ frame: CGRect, opacity: Double, _ c: Canvas) {
        c.fill(frame, .capsule(frame.height, frame.size), palette.ink(.token("text"), "text").opaque((palette.isDark ? 0.12 : 0.08) * opacity))
    }

    private func drawItems(_ tabs: TabGroup, _ e: Element, _ c: Canvas, _ visible: Area, _ ink: String?, outside: CGRect) {
        let frame = CGRect(origin: .zero, size: e.frame.size).insetBy(dx: -16, dy: -16), area = c.t.area(frame).shared(visible)
        let cut = !area.isEmpty && c.grouped(area, clears: false) {
            drawItems(tabs, e, c, visible, ink)
            var stencil = c
            (stencil.alpha, stencil.clips, stencil.blend) = (1, [], nil)
            loom_group_next()
            stencil.fill(frame, Radii(0), Ink(0, 0, 0))
            loom_group_next()
            stencil.fill(outside, .capsule(min(outside.width, outside.height), outside.size), Ink(0, 0, 0))
            return c.finish(.erase) && c.finish(.mask)
        }
        if !cut { drawItems(tabs, e, c, visible, ink) }
    }

    private func drawItems(_ tabs: TabGroup, _ e: Element, _ c: Canvas, _ visible: Area, _ ink: String?, inside: CGRect, magnified: Double = 1) {
        c.clipping(inside, .capsule(min(inside.width, inside.height), inside.size), mixes: true) { c in
            tabs.magnification = CGFloat(magnified)
            drawItems(tabs, e, c, c.t.area(inside).shared(visible), ink)
            tabs.magnification = 1
        }
    }

    private func drawItems(_ tabs: TabGroup, _ e: Element, _ c: Canvas, _ visible: Area, _ ink: String?) {
        tabs.ink = ink
        drawOnce(e, c, visible)
        tabs.ink = nil
    }

    func drawInked(_ e: Element, _ look: Look, _ ink: String, _ tabs: TabGroup, _ c: Canvas, _ visible: Area) {
        tabs.ink = nil
        defer { tabs.ink = ink }
        let frame = e.frame.insetBy(dx: -8, dy: -8), area = c.t.area(frame).shared(visible)
        guard !area.isEmpty else { return }
        let inked = c.grouped(area, clears: false) {
            c.fill(frame, palette.ink(.token(ink), ink))
            loom_group_next()
            draw(e, look, c, visible)
            return c.finish(.mask)
        }
        if !inked { draw(e, look, c, visible) }
    }
}

private extension Canvas {
    func shade(_ look: TabLens.Look) {
        let r = t.bounds(look.frame), side = Float(min(r.width, r.height)) / 2, k = t.magnitude * look.optics
        loom_shadow(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height), side, side, side, side, 0, Float(7 * k), Float(3 * k), 0, true, Ink(0, 0, 0, 0.06 * look.optics * alpha).packed)
    }
}

private extension Radii {
    static func capsule(_ side: CGFloat, _ size: CGSize) -> Radii {
        var radii = Radii(Double(side) / 2).clamped(size)
        radii.isSmooth = true
        return radii
    }
}
