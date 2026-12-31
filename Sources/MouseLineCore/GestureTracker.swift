import Foundation

/// Per-gesture settings, captured when the right button goes down.
public struct TrackerSettings: Equatable, Sendable {
    public var recognizer: RecognizerSettings
    /// Gesture ids that have an action. Strokes recognized as any other shape act as a normal right click.
    public var boundGestures: Set<String>
    /// Holding the button still for `holdDelay` seconds hands the press to the app (opens the context menu).
    public var holdToOpenMenu: Bool
    public var holdDelay: TimeInterval
    /// Drifts within this radius (in points) count as holding still and show no trail.
    public var holdMoveTolerance: Double
    /// Upper bound on stored points; longer strokes are thinned out (recognition resamples anyway).
    public var maxPoints: Int
    /// Calibration: strokes at least `captureMinLength` long are handed over as
    /// `.capturedStroke` instead of being recognized; nothing runs. Shorter ones stay clicks.
    public var captureStrokes: Bool
    public var captureMinLength: Double

    public init(
        recognizer: RecognizerSettings = .init(), boundGestures: Set<String> = [],
        holdToOpenMenu: Bool = true, holdDelay: TimeInterval = 0.5,
        holdMoveTolerance: Double = 6, maxPoints: Int = 4000,
        captureStrokes: Bool = false, captureMinLength: Double = 15
    ) {
        self.recognizer = recognizer
        self.boundGestures = boundGestures
        self.holdToOpenMenu = holdToOpenMenu
        self.holdDelay = holdDelay
        self.holdMoveTolerance = holdMoveTolerance
        self.maxPoints = maxPoints
        self.captureStrokes = captureStrokes
        self.captureMinLength = captureMinLength
    }
}

/// The decision logic of the gesture monitor, free of CGEvent so it can be unit-tested.
///
/// The monitor feeds it right-button and Esc events and applies the returned
/// `Output`: what to do with the event itself, plus side effects (trail, keyboard
/// monitoring, running an action).
public struct GestureTracker {
    public enum Phase: Equatable, Sendable {
        /// Not drawing; events pass through.
        case idle
        /// Right button is down and its events are being swallowed.
        case tracking
        /// Esc was pressed; swallow the rest of this press.
        case cancelled
        /// The press was handed to the app (hold-to-open-menu); let the rest of it through.
        case passthrough
    }

    public enum EventDecision: Equatable, Sendable {
        case pass
        case swallow
        /// Replay the swallowed button-down, then let this (button-up) event through.
        case replayDownThenPass
    }

    public enum Effect: Equatable, Sendable {
        case beginTrail(StrokePoint)
        case extendTrail(StrokePoint)
        case endTrail(animated: Bool)
        case setKeyboardMonitoring(Bool)
        case runGesture(id: String, distance: Double)
        /// Calibration mode: the finished stroke, to be measured instead of run.
        case capturedStroke([StrokePoint])
        case cancelled
        /// Post the swallowed button-down right now (no current event to piggyback on).
        case replayDownNow
    }

    public struct Output: Equatable, Sendable {
        public var decision: EventDecision
        public var effects: [Effect]

        public init(_ decision: EventDecision, _ effects: [Effect] = []) {
            self.decision = decision
            self.effects = effects
        }
    }

    public private(set) var phase = Phase.idle
    public private(set) var points: [StrokePoint] = []
    /// Increases with every tracked press; lets timers detect that they belong to an old press.
    public private(set) var serial = 0

    private var recognizer: Recognizer
    private var settings = TrackerSettings()
    private var start = StrokePoint(0, 0)
    private var isDrawing = false

    public init(recognizer: Recognizer = Recognizer()) {
        self.recognizer = recognizer
    }

    /// Replaces the templates (e.g. after custom gestures changed). Takes effect from the next press.
    public mutating func setTemplates(_ templates: [GestureTemplate]) {
        recognizer = Recognizer(templates: templates)
    }

    // MARK: - Inputs

    /// `active` is false when gestures are disabled globally or for the app under the cursor.
    public mutating func rightMouseDown(at p: StrokePoint, settings: TrackerSettings, active: Bool) -> Output {
        // A previous press whose button-up we never saw (e.g. the tap was disabled): drop it.
        let cleanup = reset()
        guard active else { return Output(.pass, cleanup) }

        self.settings = settings
        serial += 1
        phase = .tracking
        points = [p]
        start = p
        return Output(.swallow, cleanup + [.setKeyboardMonitoring(true)])
    }

    public mutating func rightMouseDragged(to p: StrokePoint) -> Output {
        switch phase {
        case .idle, .passthrough:
            return Output(.pass)
        case .cancelled:
            return Output(.swallow)
        case .tracking:
            guard append(p) else { return Output(.swallow) }
            // Keep every sample for recognition, but don't paint a dot for click jitter.
            if !isDrawing {
                guard start.distance(to: p) > settings.holdMoveTolerance else { return Output(.swallow) }
                isDrawing = true
                return Output(.swallow, [.beginTrail(start), .extendTrail(p)])
            }
            return Output(.swallow, [.extendTrail(p)])
        }
    }

    public mutating func rightMouseUp(at p: StrokePoint) -> Output {
        switch phase {
        case .idle:
            return Output(.pass)
        case .passthrough:
            phase = .idle
            return Output(.pass)
        case .cancelled:
            phase = .idle
            return Output(.swallow)
        case .tracking:
            append(p)
            let stroke = points
            if settings.captureStrokes, StrokeGeometry.pathLength(stroke) >= settings.captureMinLength {
                return Output(.swallow, finishTracking(animated: true) + [.capturedStroke(stroke)])
            }
            if case .gesture(let id, let distance) = recognizer.recognize(stroke, settings: settings.recognizer),
               settings.boundGestures.contains(id) {
                return Output(.swallow, finishTracking(animated: true) + [.runGesture(id: id, distance: distance)])
            }
            // A click, an unknown shape, or a shape without an action: behave like a normal right click.
            return Output(.replayDownThenPass, finishTracking())
        }
    }

    public mutating func escapePressed() -> Output {
        guard phase == .tracking else { return Output(.pass) }
        return Output(.swallow, finishTracking(next: .cancelled) + [.cancelled])
    }

    /// Called `settings.holdDelay` seconds after the press with the `serial` it was scheduled for.
    public mutating func holdTimerFired(serial: Int) -> [Effect] {
        guard phase == .tracking, serial == self.serial, settings.holdToOpenMenu, !isDrawing
        else { return [] }
        return finishTracking(next: .passthrough) + [.replayDownNow]
    }

    /// Abandons the current press (e.g. after the system disabled the event tap).
    public mutating func reset() -> [Effect] {
        finishTracking()
    }

    private mutating func finishTracking(next: Phase = .idle, animated: Bool = false) -> [Effect] {
        var effects: [Effect] = []
        if isDrawing { effects.append(.endTrail(animated: animated)) }
        if phase == .tracking { effects.append(.setKeyboardMonitoring(false)) }
        phase = next
        isDrawing = false
        points = []
        return effects
    }

    // MARK: - Points

    /// Adds a point; returns false if it was a duplicate of the last one.
    @discardableResult
    private mutating func append(_ p: StrokePoint) -> Bool {
        if let last = points.last, last == p { return false }
        points.append(p)
        if points.count > settings.maxPoints {
            // Keep every other point (and always the newest one).
            let newest = points[points.count - 1]
            points = stride(from: 0, to: points.count - 1, by: 2).map { points[$0] } + [newest]
        }
        return true
    }
}
