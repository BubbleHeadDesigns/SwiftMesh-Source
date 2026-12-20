import SwiftUI

/// Schedules an action on the next runloop turn to escape the current
/// transaction. Useful to avoid "updated twice in one frame" and layout
/// timing races when responding to notifications or scroll changes.
@MainActor
public func onNextRunloop(_ action: @escaping @MainActor @Sendable () -> Void) {
    DispatchQueue.main.async(execute: action)
}

/// A modifier that tracks whether a scroll view is near its bottom edge,
/// writing into a binding only when the tri-state changes to reduce churn.
///
/// - Threshold is in points from the maximum content offset.
/// - The binding is set to true when within the threshold; false otherwise.
public struct TracksBottomProximity: ViewModifier {
    private let threshold: CGFloat
    @Binding private var isAtBottom: Bool

    public init(threshold: CGFloat, isAtBottom: Binding<Bool>) {
        self.threshold = threshold
        self._isAtBottom = isAtBottom
    }

    public func body(content: Content) -> some View {
        // Ignore transient overscroll while newly inserted rows are being measured.
        // Defer the binding change to avoid mutating the layout during this pass.
        content.onScrollGeometryChange(for: Int.self) { geometry in
            let maxOffset = max(0, geometry.contentSize.height - geometry.containerSize.height)
            let distanceFromBottom = maxOffset - geometry.contentOffset.y
            if distanceFromBottom < 0 { return -1 }
            return distanceFromBottom <= threshold ? 1 : 0
        } action: { _, state in
            guard state >= 0 else { return }
            let newValue = (state == 1)
            // Defer to escape the current layout transaction.
            onNextRunloop {
                if newValue != isAtBottom { isAtBottom = newValue }
            }
        }
    }
}

public extension View {
    /// Tracks whether a scroll view is near its bottom edge, updating the
    /// binding only when it crosses the threshold.
    func tracksBottomProximity(threshold: CGFloat = 150, isAtBottom: Binding<Bool>) -> some View {
        modifier(TracksBottomProximity(threshold: threshold, isAtBottom: isAtBottom))
    }
}
