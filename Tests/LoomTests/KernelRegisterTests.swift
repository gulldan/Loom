import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class KernelRegisterTests: XCTestCase {
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }

    private struct ExpressionMaker {
        var random: Seeded
        var items = 0

        mutating func pick(_ choices: [String]) -> String { choices.randomElement(using: &random) ?? "" }

        mutating func scoped(_ body: (inout ExpressionMaker, String) -> String) -> String {
            items += 1
            defer { items -= 1 }
            return body(&self, "r\(items)")
        }

        mutating func number(_ depth: Int) -> String {
            let next = depth - 1
            switch depth > 0 ? Int.random(in: 0..<13, using: &random) : 13 {
            case 0...3: return "(\(number(next)) \(pick(["+", "-", "*", "/", "%"])) \(number(next)))"
            case 4: return "\(pick(["min", "max"]))(\(number(next)), \(number(next)))"
            case 5: return "(\(condition(next)) ? \(number(next)) : \(number(next)))"
            case 6: return "twice(\(number(next)))"
            case 7: return "indexOf(\(text(next)), \(text(next)))"
            case 8: return "count(\(list(next)))"
            case 9: return scoped { "sum(rows, \($1) => \($0.number(next)))" }
            case 10: return scoped { "reduce(rows, 0, (s, \($1)) => s + \($0.number(next)))" }
            case 11: return "(\(number(next)) ?? \(number(next)))"
            default: return pick(["a", "b", "2", "0.5", "-3", "count(words)"] + (items > 0 ? ["r\(items).x", "r\(items).y", "r\(items).gone"] : []))
            }
        }

        mutating func text(_ depth: Int) -> String {
            let next = depth - 1
            switch depth > 0 ? Int.random(in: 0..<8, using: &random) : 8 {
            case 0: return "lower(\(text(next)))"
            case 1: return "upper(\(text(next)))"
            case 2: return "substring(\(text(next)), \(number(next)), \(number(next)))"
            case 3: return "(\(text(next)) + \(text(next)))"
            case 4: return "\"\\(\(number(next))):\\(\(text(next)))\""
            case 5: return "label(\(text(next)), \(number(next)))"
            case 6: return "str(\(number(next)))"
            default: return pick(["t", "\"An\"", "\"n\"", "words[1]"] + (items > 0 ? ["r\(items).name"] : []))
            }
        }

        mutating func condition(_ depth: Int) -> String {
            let next = depth - 1
            switch depth > 0 ? Int.random(in: 0..<8, using: &random) : 8 {
            case 0...1: return "\(number(next)) \(pick(["<", "<=", ">", ">=", "==", "!="])) \(number(next))"
            case 2: return "(\(condition(next)) \(pick(["&&", "||"])) \(condition(next)))"
            case 3: return "!(\(condition(next)))"
            case 4: return "contains(\(text(next)), \(text(next)))"
            case 5: return "contains(words, \(text(next)))"
            case 6: return scoped { "any(rows, \($1) => \($0.condition(next)))" }
            default: return pick(["a > b", "t == \"Anna\""] + (items > 0 ? ["r\(items).on"] : []))
            }
        }

        mutating func list(_ depth: Int) -> String {
            let next = depth - 1
            switch depth > 0 ? Int.random(in: 0..<7, using: &random) : 7 {
            case 0: return scoped { "map(rows, \($1) => \($0.number(next)))" }
            case 1: return scoped { "map(rows, \($1) => [\"x\": \($0.number(next)), \"name\": \($0.text(next))])" }
            case 2: return scoped { "filter(rows, \($1) => \($0.condition(next)))" }
            case 3: return scoped { "sortBy(rows, \($1) => \($0.number(next)))" }
            case 4: return "[\(number(next)), \(text(next)), \(number(next))]"
            case 5:
                let source = list(next)
                return scoped { "map(\(source), \($1) => \($0.text(next)))" }
            default: return pick(["rows", "words", "range(3)"])
            }
        }
    }

    private final class Reentrant: LoomEnvironment {
        var depth = 0
        var calls = 0
        var again: ((Int) -> Void)?

        func localized(_ key: String) -> String {
            calls += 1
            if depth < 3 {
                depth += 1
                again?(depth)
                depth -= 1
            }
            return "<\(key)>"
        }
    }

    private static func row(_ number: Int) -> Value {
        .record(["name": .string(["Anna", "bAn", "Ünal", "cafe\u{301}", ""][number % 5]), "x": .int(number * 3 % 7), "y": .double(Double(number) * 0.5), "on": .bool(number % 3 == 0)])
    }

    private static let lists: [Value] = [
        .list((0..<6).map(row)),
        .list([]),
        .list((0..<40).map { row(41 - $0) }),
        .list([.record(["name": .int(4), "x": .string("4"), "y": .null, "on": .int(1)]), .null, .int(7), .list([.int(1)]), row(2)]),
    ]

    private static let arguments: [[Value]] = [
        [.int(2), .int(3), .string("Anna")], [.double(-0.5), .int(0), .string("")], [.string("4"), .null, .int(12)],
        [.int(.max), .double(1e9), .string("An unAnswered cafe\u{301} an")], [.double(.nan), .bool(true), .list([.int(1)])],
    ]

    private func assertReleased(_ kernel: Kernel, _ label: @autoclosure () -> String, line: UInt = #line) {
        guard let file = kernel.spare else { return XCTFail("no registers: \(label())", line: line) }
        XCTAssertTrue(file.regs.v.allSatisfy { $0 == .null }, label(), line: line)
        XCTAssertTrue(file.regs.l.allSatisfy(\.isEmpty), label(), line: line)
        XCTAssertTrue(file.regs.lgen.allSatisfy { $0 == 0 }, label(), line: line)
        XCTAssertTrue(zip(file.regs.s, kernel.sInit).allSatisfy { $0.bits == $1.bits && $0.tag == $1.tag }, label(), line: line)
        XCTAssertTrue(file.regs.frame.memos.allSatisfy { $0.at == 0 }, label(), line: line)
        XCTAssertTrue(file.regs.frame.slots.isEmpty && file.regs.frame.target.isEmpty && file.regs.frame.locals.isEmpty, label(), line: line)
        XCTAssertTrue(file.regs.frame.args.isEmpty && file.regs.frame.program.isEmpty && file.regs.frame.log.undo.isEmpty, label(), line: line)
        XCTAssertTrue(file.regs.frame.env == nil && file.regs.frame.loop == nil, label(), line: line)
        XCTAssertTrue(file.regs.frame.lastLower == nil && file.regs.frame.lastIndexOf == nil && file.regs.frame.lastSubstr == nil, label(), line: line)
        guard case .first = file.regs.frame.membership else { return XCTFail("membership: \(label())", line: line) }
    }

    @discardableResult
    private func assertLikeFresh(_ loop: KLoop, _ slots: [Value], _ locals: [Value], limit: Int, _ environment: LoomEnvironment?, _ plain: LoomEnvironment?, _ program: [Expr], line: UInt = #line) -> Bool {
        var reusedSlots = slots, reusedLocals = locals, freshSlots = slots, freshLocals = locals
        weak var released: KLoopRun?
        let done: Bool
        do {
            let run = KLoopRun(limit: limit, start: 0)
            released = run
            done = loop.run(&reusedSlots, &reusedLocals, environment, program, run)
        }
        XCTAssertNil(released, line: line)
        XCTAssertEqual(done, loop.instance().run(&freshSlots, &freshLocals, plain, program, KLoopRun(limit: limit, start: 0)), line: line)
        XCTAssertEqual(reusedSlots.map(\.text), freshSlots.map(\.text), line: line)
        XCTAssertEqual(reusedLocals.map(\.text), freshLocals.map(\.text), line: line)
        return done
    }

    private func program(_ handlers: String) throws -> LoomRuntime {
        let runtime = LoomRuntime(document: try LoomCompiler.compile("""
        state rows = []
        state words = map(range(40), i => ["An", "Anna", "cafe\u{301}", "4", ""][i % 5])
        state out = 0
        func twice(n) = n * 2
        func label(text, n) = n > 1 ? lower(text) + str(n) : text
        \(handlers)
        VStack { Text("registers") }
        """), trust: .app)
        runtime.set("rows", KernelRegisterTests.lists[0])
        _ = runtime.flush()
        return runtime
    }

    private func kernels(_ runtime: LoomRuntime, speculate: Bool) -> [(expression: Int, kernel: Kernel)] {
        runtime.document.exprs.indices.compactMap { index in
            guard runtime.document.exprs[index].compiles, let kernel = Kernel.build(index, runtime.document.exprs, speculate: speculate) else { return nil }
            return (index, kernel)
        }
    }

    func testReusedRegistersGiveWhatFreshOnesAndTheInterpreterGive() throws {
        var maker = ExpressionMaker(random: Seeded(state: 480))
        var random = Seeded(state: 481)
        let sources = (0..<400).map { number in
            [maker.number(3), maker.text(3), maker.condition(3), maker.list(3)][number % 4]
        }
        let runtime = try program(sources.enumerated().map { "on t\($0.offset)(a, b, t) { out = \($0.element) }" }.joined(separator: "\n"))
        let rowsAt = try XCTUnwrap(runtime.document.state.firstIndex { $0.name == "rows" })
        var ran = 0, failed = 0
        for speculate in [true, false] {
            for (index, kernel) in kernels(runtime, speculate: speculate) {
                for _ in 0..<12 {
                    var slots = runtime.slots
                    slots[rowsAt] = try XCTUnwrap(KernelRegisterTests.lists.randomElement(using: &random))
                    let locals = try XCTUnwrap(KernelRegisterTests.arguments.randomElement(using: &random))
                    var steps = 0, freshSteps = 0
                    let result = kernel.run(slots, ValueBuffer(locals), nil, runtime.document.exprs, &steps)
                    let fresh = kernel.instance().run(slots, ValueBuffer(locals), nil, runtime.document.exprs, &freshSteps)
                    XCTAssertEqual(steps, freshSteps, "expression \(index)")
                    assertReleased(kernel, "expression \(index)")
                    guard let result, let fresh else {
                        XCTAssertTrue(result == nil && fresh == nil, "expression \(index)")
                        failed += 1
                        continue
                    }
                    ran += 1
                    let expected = VM.eval(runtime.document.exprs[index], slots: slots, locals: locals, env: nil, program: runtime.document.exprs)
                    XCTAssertTrue(KConstant.identical(result, fresh), "expression \(index): reused \(result.text) fresh \(fresh.text)")
                    XCTAssertTrue(KConstant.identical(result, expected), "expression \(index): kernel \(result.text) interpreter \(expected.text)")
                }
            }
        }
        XCTAssertGreaterThan(ran, 4_000)
        XCTAssertGreaterThan(failed, 100)
    }

    func testARunLetsGoOfTheEnvironmentAndOfWhatItRead() throws {
        let runtime = try program("""
        on text(a, b, t) { out = map(rows, r => l10n("K") + lower(r.name) + substring(t, 0, 2) + str(indexOf(t, r.name)) + str(contains(words, r.name))) }
        on lists(a, b, t) { out = map(range(a), i => [t, b, i * 2]) }
        """)
        var succeeded = 0, failed = 0
        for (index, kernel) in kernels(runtime, speculate: true) {
            for count in [Value.int(3), .int(90_000), .string("x")] {
                weak var environment: DefaultEnvironment?
                do {
                    let strings = DefaultEnvironment(strings: ["K": "k"])
                    environment = strings
                    var steps = 0
                    let result = kernel.run(runtime.slots, ValueBuffer([count, .int(1), .string("Anna can")]), strings, runtime.document.exprs, &steps)
                    if result == nil { failed += 1 } else { succeeded += 1 }
                }
                XCTAssertNil(environment, "expression \(index)")
                assertReleased(kernel, "expression \(index)")
            }
        }
        XCTAssertGreaterThan(succeeded, 2)
        XCTAssertGreaterThan(failed, 0)
    }

    func testAKernelThatRunsInsideItselfKeepsEveryResult() throws {
        let runtime = try program("""
        on nested(a, b, t) { out = [lower(t), map(rows, r => [r.name, l10n("K"), map([1, 2], n => lower(t) + str(n * a) + l10n("L"))]), a * 2, str(b) + t] }
        """)
        let programs = runtime.document.exprs, slots = runtime.slots
        let (index, kernel) = try XCTUnwrap(kernels(runtime, speculate: true).max { runtime.document.exprs[$0.expression].code.count < runtime.document.exprs[$1.expression].code.count })
        func expected(_ locals: [Value]) -> Value {
            VM.eval(programs[index], slots: slots, locals: locals, env: DefaultEnvironment(strings: ["K": "<K>", "L": "<L>"]), program: programs)
        }
        weak var environment: Reentrant?
        do {
            let reentrant = Reentrant()
            environment = reentrant
            reentrant.again = { [unowned reentrant] depth in
                let locals = KernelRegisterTests.arguments[depth]
                var steps = 0
                let result = kernel.run(slots, ValueBuffer(locals), reentrant, programs, &steps)
                if let result { XCTAssertEqual(result.text, expected(locals).text, "depth \(depth)") }
            }
            for locals in KernelRegisterTests.arguments.prefix(2) {
                var steps = 0
                let result = kernel.run(slots, ValueBuffer(locals), reentrant, programs, &steps)
                XCTAssertEqual(result, expected(locals))
                assertReleased(kernel, "after \(locals)")
            }
            XCTAssertGreaterThan(reentrant.calls, 500)
        }
        XCTAssertNil(environment)
    }

    func testARunThatFailsLeavesNothingForTheNextOne() throws {
        let runtime = try program("""
        on long(a, b, t) { out = sum(map(range(a), i => i * 2 + b)) }
        on deep(a, b, t) { out = map(range(3), i => map(range(a), j => map(range(4), k => i * j + k + twice(b)))) }
        """)
        var failed = 0
        for (index, kernel) in kernels(runtime, speculate: true) {
            for count in [3, 90_000, 4, 60_000, 60_000, 2] {
                let locals: [Value] = [.int(count), count == 4 ? .string("4") : .int(1), .null]
                var steps = 7
                let result = kernel.run(runtime.slots, ValueBuffer(locals), nil, runtime.document.exprs, &steps)
                assertReleased(kernel, "expression \(index) count \(count)")
                if let result {
                    XCTAssertEqual(result, VM.eval(runtime.document.exprs[index], slots: runtime.slots, locals: locals, env: nil, program: runtime.document.exprs), "expression \(index) count \(count)")
                } else {
                    XCTAssertEqual(steps, 7, "expression \(index) count \(count)")
                    XCTAssertTrue(count > 3, "expression \(index) count \(count)")
                    failed += 1
                }
            }
        }
        XCTAssertGreaterThanOrEqual(failed, 6)
    }

    func testNestedLoopsAndLoopsThatRunInsideThemselves() throws {
        let document = try LoomCompiler.compile("""
        state ents = map(range(12), i => ["x": i, "tag": "e" + str(i)])
        state grid = map(range(6), i => i)
        state names = ["Anna", "Bob"]
        state total = 0
        on nested(d) { var s = 0; for e, i in ents { for j in range(4) { grid[j] = grid[j] + e.x * d; ents[i].x = ents[i].x + 1 }; s = s + i }; total = s }
        on tags(d) { for i in range(count(ents)) { ents[i].tag = lower(ents[i].tag) + l10n("K") + str(indexOf(ents[i].tag, "K") + d) } }
        on names(d) { names = map(names, n => substring(lower(n), 0, 3) + l10n("K") + str(d)) }
        VStack { Text("loops") }
        """)
        weak var released: Reentrant?
        do {
            let environment = Reentrant(), plain = Reentrant()
            released = environment
            plain.depth = 3
            let fast = LoomRuntime(document: document, environment: environment, trust: .app)
            let slow = LoomRuntime(document: document, environment: plain, trust: .app)
            slow.compiledTiers = false
            var inside = 0
            environment.again = { [unowned environment, unowned fast] _ in
                for loop in fast.loopKernels.values {
                    self.assertLikeFresh(loop, slow.slots, [Value](repeating: .int(1), count: Swift.max(3, loop.localCount)), limit: 1_000, environment, plain, document.exprs)
                    inside += 1
                }
                for kernel in fast.inPlaceKernels.values {
                    var items: [Value] = [.string("Zoe"), .string("Yan")], steps = 0
                    let again = kernel.runInPlace(&items, slow.slots, ValueBuffer([.int(5)]), environment, document.exprs, &steps, KLoopRun(limit: 1_000, start: 0))
                    XCTAssertEqual(items, again ? [.string("zoe<K>5"), .string("yan<K>5")] : [.string("Zoe"), .string("Yan")])
                    inside += 1
                }
            }
            for round in 0..<40 {
                for name in ["nested", "tags", "names"] {
                    let argument: Value = round % 7 == 6 ? .string("a") : .int(round)
                    fast.handle(name, [argument])
                    slow.handle(name, [argument])
                    XCTAssertEqual(fast.slots.map(\.text), slow.slots.map(\.text), "\(name) round \(round)")
                    for kernel in fast.loopKernels.values.map(\.kernel) + fast.inPlaceKernels.values { assertReleased(kernel, "\(name) round \(round)") }
                    _ = fast.flush()
                    _ = slow.flush()
                }
            }
            XCTAssertGreaterThan(fast.loopKernels.count, 1)
            XCTAssertEqual(fast.inPlaceKernels.count, 1)
            XCTAssertGreaterThan(inside, 100)
        }
        XCTAssertNil(released)
    }

    func testTheLastStepOfTheLimitIsStillUsed() throws {
        let runtime = try program("""
        on sums(a, b, t) { out = sum(map(rows, r => r.y * a)) }
        on shout(n) { words = map(words, w => upper(w) + "!") }
        """)
        for _ in 0..<20 { runtime.handle("shout", [.int(1)]) }
        let inPlace = try XCTUnwrap(runtime.inPlaceKernels.values.first), words: [Value] = [.string("a"), .string("b")]
        var runs: [(inout Int) -> Bool] = kernels(runtime, speculate: true).map { _, kernel in
            { kernel.run(runtime.slots, ValueBuffer([.int(2), .int(1), .null]), nil, runtime.document.exprs, &$0) != nil }
        }
        runs.append { steps in
            var items = words
            let done = inPlace.runInPlace(&items, runtime.slots, .empty, nil, runtime.document.exprs, &steps, KLoopRun(limit: 0, start: 0))
            XCTAssertEqual(items, done ? [.string("A!"), .string("B!")] : words)
            return done
        }
        for (number, run) in runs.enumerated() {
            var cost = 0
            XCTAssertTrue(run(&cost), "run \(number)")
            for over in [0, 1] {
                var steps = VM.stepLimit - cost + over
                XCTAssertEqual(run(&steps), over == 0, "run \(number)")
                XCTAssertEqual(steps, over == 0 ? VM.stepLimit : VM.stepLimit - cost + over, "run \(number)")
            }
        }
        assertReleased(inPlace, "in place")
    }

    func testALoopThatStopsAtItsLimitLeavesNothingForTheNextOne() throws {
        let runtime = try program("""
        on fill(n) { var last = "none"; for i in range(n) { last = lower(words[i % 5]); words[i % 5] = last + str(i % 3) }; out = last }
        """)
        for _ in 0..<20 { runtime.handle("fill", [.int(3)]) }
        let loop = try XCTUnwrap(runtime.loopKernels.values.first)
        var locals = [Value](repeating: .null, count: loop.localCount)
        locals[0] = .int(20)
        var stopped = 0
        for limit in [40, 7, 1_000, 1, 0, 25] {
            if !assertLikeFresh(loop, runtime.slots, locals, limit: limit, nil, nil, runtime.document.exprs) { stopped += 1 }
            assertReleased(loop.kernel, "limit \(limit)")
        }
        XCTAssertGreaterThan(stopped, 2)
    }
}
