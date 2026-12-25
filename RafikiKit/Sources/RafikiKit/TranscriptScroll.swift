import CoreGraphics

/// Where a transcript is scrolled to, and whether it follows new messages.
public struct TranscriptScroll: Equatable, Sendable {
    /// The bottom edge of what is visible, in content coordinates.
    public var visibleBottom: CGFloat
    public var viewportHeight: CGFloat
    public var contentHeight: CGFloat

    public init(visibleBottom: CGFloat, viewportHeight: CGFloat, contentHeight: CGFloat) {
        self.visibleBottom = visibleBottom
        self.viewportHeight = viewportHeight
        self.contentHeight = contentHeight
    }

    public var isAtBottom: Bool {
        visibleBottom >= contentHeight - 24
    }

    /// Whether the list follows after moving from `old` to `new`. Only a move at constant
    /// sizes is the user scrolling away. A new message or the keyboard also takes the bottom
    /// out of view, and the list must then go to it.
    public static func follows(_ following: Bool, from old: Self, to new: Self) -> Bool {
        if new.isAtBottom { return true }
        if new.viewportHeight == old.viewportHeight, new.contentHeight == old.contentHeight {
            return false
        }
        return following
    }
}
