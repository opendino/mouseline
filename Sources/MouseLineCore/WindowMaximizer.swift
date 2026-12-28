import CoreGraphics

/// Window identity matters even when two windows have the same title and frame.
/// Keep only recent entries so closed windows cannot accumulate indefinitely.
package struct WindowMaximizer<Window: Equatable> {
    private struct Entry {
        let window: Window
        let original: CGRect
        let area: CGRect
        let maximized: CGRect
    }

    private var entries: [Entry] = []

    package init() {}

    /// Apps can constrain their window sizes. Compare against the frame actually
    /// applied, allowing for rounding, so manual moves and resizes start a new cycle.
    package mutating func toggle(_ window: Window, current: CGRect, area: CGRect,
                                 apply: (CGRect) -> CGRect?) {
        guard !current.isEmpty, !area.isEmpty else { return }
        if let index = entries.firstIndex(where: { $0.window == window }) {
            let saved = entries[index]
            if matches(current, saved.maximized) || matches(current, area) {
                let target = saved.area == area ? saved.original
                    : proportionalFrame(saved.original, from: saved.area, to: area)
                // Retain the restore point if the app ignores the request.
                if let result = apply(target), !matches(result, current) {
                    entries.remove(at: index)
                }
                return
            }
            entries.remove(at: index)
        }

        guard !matches(current, area), let result = apply(area),
              !result.isEmpty, !matches(result, current) else { return }
        if entries.count >= 128 { entries.removeFirst() }
        entries.append(Entry(window: window, original: current, area: area, maximized: result))
    }

    private func matches(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= 1 && abs(lhs.minY - rhs.minY) <= 1 &&
        abs(lhs.width - rhs.width) <= 1 && abs(lhs.height - rhs.height) <= 1
    }
}

/// Maps `rect` from one area to another, keeping its relative position and size,
/// then clamps the result so it lies entirely inside `to`.
package func proportionalFrame(_ rect: CGRect, from: CGRect, to: CGRect) -> CGRect {
    let scaleX = to.width / from.width
    let scaleY = to.height / from.height
    let width = min(rect.width * scaleX, to.width)
    let height = min(rect.height * scaleY, to.height)
    var x = to.minX + (rect.minX - from.minX) * scaleX
    var y = to.minY + (rect.minY - from.minY) * scaleY
    x = min(max(x, to.minX), to.maxX - width)
    y = min(max(y, to.minY), to.maxY - height)
    return CGRect(x: x, y: y, width: width, height: height)
}
