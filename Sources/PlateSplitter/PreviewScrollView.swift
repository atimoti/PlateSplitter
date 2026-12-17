//
//  PreviewScrollView.swift — Plate Splitter
//
//  A scroll view that pans when dragged.
//
//  NSScrollView moves only by its scroll bars or a trackpad gesture, so with a
//  mouse the proof preview could not be repositioned. This subclass treats a
//  press and drag as a grab: the document follows the pointer, clamped to its
//  own bounds, and the scroll bars stay in step.
//

import AppKit

final class PreviewScrollView: NSScrollView {

    private var dragStart: NSPoint?
    private var originStart: NSPoint?

    private var scrollable: Bool {
        guard let document = documentView else { return false }
        let clip = contentView.bounds.size
        return document.frame.width > clip.width + 0.5
            || document.frame.height > clip.height + 0.5
    }

    /// Reported after AppKit relayouts the scroll view's parts — a window
    /// resize, a scroller appearing or disappearing.
    var onResize: (() -> Void)?

    /// AppKit calls tile() whenever the scroll view's own layout changes. The
    /// clip view has its new size by then, so the document must be recomputed
    /// or the proof keeps the size it was built at and drifts to a corner.
    override func tile() {
        super.tile()
        onResize?()
    }

    override func mouseDown(with event: NSEvent) {
        guard scrollable else {
            super.mouseDown(with: event)
            return
        }
        dragStart = event.locationInWindow
        originStart = contentView.bounds.origin
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart, let originStart else { return }

        let moved = NSPoint(x: event.locationInWindow.x - dragStart.x,
                            y: event.locationInWindow.y - dragStart.y)

        let document = documentView?.frame.size ?? .zero
        let clip = contentView.bounds.size
        let maxX = max(0, document.width - clip.width)
        let maxY = max(0, document.height - clip.height)

        // The content follows the pointer: dragging right moves the visible
        // window left in the document, dragging down moves it up.
        let origin = NSPoint(
            x: min(max(0, originStart.x - moved.x), maxX),
            y: min(max(0, originStart.y - moved.y), maxY)
        )

        contentView.scroll(to: origin)
        reflectScrolledClipView(contentView)
    }

    override func mouseUp(with event: NSEvent) {
        if dragStart != nil { NSCursor.pop() }
        dragStart = nil
        originStart = nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if scrollable {
            addCursorRect(contentView.frame, cursor: .openHand)
        }
    }
}
