#if os(macOS)
    import AppKit
    import SwiftUI

    /// Pages the scroll view around a `ScrollPagerView` at once, for a window whose keyboard
    /// focus is somewhere else.
    @MainActor
    final class ScrollPager {
        fileprivate weak var view: NSView?

        func page(down: Bool) {
            guard let scrollView = view?.enclosingScrollView else { return }
            let clip = scrollView.contentView
            // A few lines stay in view, as with the system's own page keys.
            let step = max(clip.bounds.height - 40, 40) * (down ? 1 : -1)
            var target = clip.bounds
            target.origin.y += clip.isFlipped ? step : -step
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scrollView.reflectScrolledClipView(clip)
        }
    }

    /// Marks the scroll view that `pager` moves. It goes in the background of the content.
    struct ScrollPagerView: NSViewRepresentable {
        let pager: ScrollPager

        func makeNSView(context: Context) -> NSView { NSView() }

        func updateNSView(_ view: NSView, context: Context) {
            pager.view = view
        }
    }
#endif
