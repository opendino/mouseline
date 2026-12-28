import CoreGraphics
import Testing
@testable import MouseLineCore

struct WindowMaximizerTests {
    let area = CGRect(x: 0, y: 25, width: 1440, height: 800)
    let left = CGRect(x: 0, y: 25, width: 720, height: 800)
    let floating = CGRect(x: 213, y: 97, width: 604, height: 530)

    @Test func toggleIsOptInAndRoundTrips() throws {
        var config = AppConfig()
        #expect(config.action(for: "Up").kind == .maximize)
        #expect(ActionKind.kinds(in: .window).contains(.toggleMaximize))
        config.bindings["Diagonal ↗"] = ActionConfig(kind: .toggleMaximize)
        let decoded = try AppConfig.decode(config.encoded())
        #expect(decoded.action(for: "Diagonal ↗").kind == .toggleMaximize)
        #expect(decoded.action(for: "Up").kind == .maximize)
    }

    @Test func tiledAndFloatingWindowsRestoreIndependently() {
        var history = WindowMaximizer<Int>()
        var a = left
        var b = floating
        history.toggle(1, current: a, area: area) { a = $0; return a }
        history.toggle(2, current: b, area: area) { b = $0; return b }
        #expect(a == area)
        #expect(b == area)
        history.toggle(1, current: a, area: area) { a = $0; return a }
        #expect(a == left)
        history.toggle(2, current: b, area: area) { b = $0; return b }
        #expect(b == floating)
        history.toggle(1, current: a, area: area) { a = $0; return a }
        #expect(a == area)
    }

    @Test func manualResizeReplacesTheRestorePoint() {
        var history = WindowMaximizer<Int>()
        history.toggle(1, current: left, area: area) { $0 }
        var frame = floating
        history.toggle(1, current: frame, area: area) { frame = $0; return frame }
        #expect(frame == area)
        history.toggle(1, current: frame, area: area) { frame = $0; return frame }
        #expect(frame == floating)
    }

    @Test func restoreOnAnotherDisplayPreservesTheTiledHalf() {
        var history = WindowMaximizer<Int>()
        history.toggle(1, current: left, area: area) { $0 }
        let external = CGRect(x: -1920, y: -300, width: 1920, height: 1080)
        var frame = external
        history.toggle(1, current: frame, area: external) { frame = $0; return frame }
        #expect(frame == CGRect(x: -1920, y: -300, width: 960, height: 1080))
    }

    @Test func constrainedSizeAndRoundingStillAllowRestore() {
        var history = WindowMaximizer<Int>()
        let constrained = area.insetBy(dx: 15, dy: 20)
        history.toggle(1, current: floating, area: area) { _ in constrained }
        var frame = constrained.offsetBy(dx: 0.5, dy: -0.5)
        history.toggle(1, current: frame, area: area) { frame = $0; return frame }
        #expect(frame == floating)
    }

    @Test func ignoredRequestsDoNotLoseOrInventRestorePoints() {
        var history = WindowMaximizer<Int>()
        history.toggle(1, current: left, area: area) { _ in left }
        history.toggle(1, current: area, area: area) { _ in
            Issue.record("No previous frame for this maximized window")
            return nil
        }
        history.toggle(1, current: floating, area: area) { $0 }
        history.toggle(1, current: area, area: area) { _ in nil }
        history.toggle(1, current: area, area: area) { _ in area }
        var frame = area
        history.toggle(1, current: frame, area: area) { frame = $0; return frame }
        #expect(frame == floating)
    }
}
