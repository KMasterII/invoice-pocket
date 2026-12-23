import AppKit
import SwiftUI

/// Transparent hit area over a thumbnail. SwiftUI owns the visible content,
/// accessibility actions and selection; AppKit supplies a real file drag.
struct FileDragSurface: NSViewRepresentable {
    let urls: [URL]
    let onClick: () -> Void
    let onOpen: () -> Void
    let onEnded: () -> Void

    func makeNSView(context: Context) -> Surface {
        let view = Surface(frame: .zero)
        view.setAccessibilityElement(false)
        view.surface = self
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Surface, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height, w.isFinite, h.isFinite else { return nil }
        return CGSize(width:w, height:h)
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.surface = self
    }

    // Reject a stale selection as a whole. A partial drag is easy to mistake
    // for a successful move of all the invoices the user checked.
    nonisolated static func filesForDrag(_ urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        var files: [URL] = []
        for url in urls {
            // Directory enumeration caches URL resource values. Fetch fresh
            // attributes so a file moved since the last scan is caught here.
            guard url.isFileURL, url.pathExtension.lowercased() == "pdf",
                  let info = try? FileManager.default.attributesOfItem(atPath: url.path),
                  info[.type] as? FileAttributeType == .typeRegular else { return [] }
            let file = url.standardizedFileURL
            if seen.insert(file).inserted { files.append(file) }
        }
        return files
    }

    final class Surface: NSView, NSDraggingSource {
        var surface: FileDragSurface?
        private var down: NSEvent?
        private var toggledOnFirstClick = false
        private var finishDrag: (() -> Void)?

        override var mouseDownCanMoveWindow: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            if let event = NSApp.currentEvent {
                switch event.type {
                case .scrollWheel, .rightMouseDown, .rightMouseUp, .rightMouseDragged:
                    return nil
                case .leftMouseDown where event.modifierFlags.contains(.control):
                    return nil
                default: break
                }
            }
            return super.hitTest(point)
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 1 { toggledOnFirstClick = false }
            if window?.firstResponder is NSTextView { window?.makeFirstResponder(nil) }
            down = event
        }

        override func mouseUp(with event: NSEvent) {
            guard let down else { return }
            self.down = nil
            guard let surface, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if down.clickCount == 2 {
                // Restore the selection on double-click before opening the PDF.
                if toggledOnFirstClick { surface.onClick() }
                toggledOnFirstClick = false
                surface.onOpen()
            } else if down.clickCount == 1 {
                // Space pressed immediately after mouse-up must use this ticket.
                toggledOnFirstClick = true
                surface.onClick()
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down, let surface else { return }
            let start = down.locationInWindow
            let now = event.locationInWindow
            guard hypot(now.x - start.x, now.y - start.y) >= 4 else { return }
            self.down = nil
            toggledOnFirstClick = false
            let files = FileDragSurface.filesForDrag(surface.urls)
            guard !files.isEmpty else { surface.onEnded(); return }

            let point = convert(now, from: nil)
            let frame = NSRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48)
            let items = files.map { url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(forFile: url.path))
                return item
            }
            finishDrag = surface.onEnded
            let session = beginDraggingSession(with: items, event: event, source: self)
            session.draggingFormation = files.count > 1 ? .stack : .none
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            // Finder decides whether it can move the original on the same volume.
            // Other destinations can accept a copy. Never offer deletion.
            context == .outsideApplication ? [.move, .copy, .generic] : []
        }

        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { false }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                             operation: NSDragOperation) {
            // A destination may have copied, moved or cancelled. Only rescan;
            // the source must never delete or relocate a file based on this flag.
            let refresh = finishDrag
            finishDrag = nil
            refresh?()
        }
    }
}
