import SwiftUI
import AppKit
import PDFKit

// Use stable invoice IDs, not file paths: Finder can rename a PDF while it is
// being viewed. A single selection can step through the visible folder; a
// multiple selection is its own preview set.
struct PreviewSession {
    private(set) var ids: [String]
    private(set) var index: Int
    var current: String { ids[index] }
    var canBack: Bool { index > 0 }
    var canForward: Bool { index + 1 < ids.count }

    init?(visible: [String], checked: Set<String>, last: String?, hovered: String?, requested: String? = nil) {
        let selected = visible.filter { checked.contains($0) }
        let group = selected.count > 1 && (requested.map { selected.contains($0) } ?? true)
        let candidates = group ? selected : visible
        ids = candidates
        guard !ids.isEmpty else { return nil }
        let start = requested ?? (last.flatMap { selected.contains($0) ? $0 : nil })
            ?? selected.first ?? hovered
        index = start.flatMap { candidates.firstIndex(of:$0) } ?? 0
    }

    mutating func step(_ direction: Int) {
        index = min(max(index + direction,0),ids.count-1)
    }

    // A folder refresh can remove a PDF while it is being viewed. Do not
    // silently substitute another invoice for the one the user was reading.
    func reconciled(with visible: [String]) -> PreviewSession? {
        let remaining = Set(visible)
        guard remaining.contains(current) else { return nil }
        var session = self
        session.ids = ids.filter { remaining.contains($0) }
        guard let newIndex = session.ids.firstIndex(of:current) else { return nil }
        session.index = newIndex
        return session
    }

    enum Action: Equatable { case toggle, dismiss, forward, back }
    static func action(key: UInt16, previewing: Bool, editing: Bool, blocked: Bool) -> Action? {
        guard !blocked, !editing else { return nil }
        if key == 49 { return .toggle }
        guard previewing else { return nil }
        switch key {
        case 53: return .dismiss
        case 123,126: return .back
        case 124,125: return .forward
        default: return nil
        }
    }
}

// Local to this window only. Text editing, menu shortcuts and other apps keep
// their own keyboard handling. The monitor doesn't need accessibility access.
struct PreviewKeys: NSViewRepresentable {
    let previewing: Bool
    let blocked: Bool
    let command: (PreviewSession.Action) -> Bool
    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.binding = self
        return view
    }
    func updateNSView(_ view:KeyView,context:Context) { view.binding = self }
    static func dismantleNSView(_ view:KeyView,coordinator:()) { view.stop() }

    final class KeyView: NSView {
        var binding: PreviewKeys?
        private var token: Any?
        override func hitTest(_ point:NSPoint) -> NSView? { nil }
        func stop() {
            if let token { NSEvent.removeMonitor(token) }
            token = nil
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            token = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow, event.window === window,
                      window.attachedSheet == nil, let current = self.binding,
                      NSEvent.pressedMouseButtons == 0,
                      event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty,
                      let action = PreviewSession.action(key:event.keyCode,previewing:current.previewing,
                        editing:window.firstResponder is NSTextView,blocked:current.blocked)
                else { return event }
                if event.isARepeat && (action == .toggle || action == .dismiss) { return nil }
                return current.command(action) ? nil : event
            }
        }
    }
}

// PDFKit reads the actual document rather than stretching the grid thumbnail.
private struct PaperView: NSViewRepresentable {
    let data: Data
    let zoom: Int
    let fitRequest: Int
    final class Coordinator {
        var zoom: Int?
        var fitRequest = 0
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context:Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
        view.displayBox = .cropBox
        view.displaysPageBreaks = false
        view.backgroundColor = NSColor(Color.fog)
        view.document = PDFDocument(data:data)
        view.autoScales = true
        return view
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PDFView, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height, w.isFinite, h.isFinite else { return nil }
        return CGSize(width:w,height:h)
    }
    func updateNSView(_ view:PDFView,context:Context) {
        // A trackpad pinch changes the PDFView scale without using our buttons.
        guard context.coordinator.zoom != zoom || context.coordinator.fitRequest != fitRequest else { return }
        context.coordinator.fitRequest = fitRequest
        context.coordinator.zoom = zoom
        if zoom == 0 {
            view.autoScales = true
        } else {
            view.autoScales = false
            view.scaleFactor = view.scaleFactorForSizeToFit * pow(1.35,CGFloat(zoom))
        }
    }
}

struct LargeInvoice: View {
    let ticket: Ticket
    let session: PreviewSession
    let step: (Int)->Void
    let close: ()->Void
    @State private var zoom = 0
    @State private var fitRequest = 0
    @State private var data: Data?
    @State private var failed = false

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                icon("xmark","关闭预览（空格或 Esc）",close)
                Text("¥"+money(ticket.invoice.cents))
                    .font(.system(size:21,weight:.semibold,design:.rounded)).monospacedDigit()
                Text(ticket.url.lastPathComponent).font(.system(size:13)).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.quiet)
                Spacer()
                icon("minus.magnifyingglass","缩小"){zoom -= 1}.disabled(zoom==0)
                Button("适合窗口"){zoom=0; fitRequest += 1}.buttonStyle(FlatButton()).disabled(data == nil)
                icon("plus.magnifyingglass","放大"){zoom += 1}.disabled(zoom>=6 || data == nil)
            }.padding(.horizontal,18).padding(.top,26).padding(.bottom,10)
            ZStack {
                Color.fog
                if let data { PaperView(data:data,zoom:zoom,fitRequest:fitRequest).padding(10) }
                else if failed { Text("这张发票已移动或无法读取，请关闭预览后重新同步。") }
                else { ProgressView() }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            HStack(spacing:15) {
                icon("chevron.left","上一张"){step(-1)}.disabled(!session.canBack)
                Text("\(session.index+1) / \(session.ids.count)").monospacedDigit()
                icon("chevron.right","下一张"){step(1)}.disabled(!session.canForward)
            }.frame(height:50).frame(maxWidth:.infinity)
                .overlay(alignment:.trailing) {
                    Text("空格或 Esc 关闭").font(.caption).foregroundStyle(Color.quiet).padding(.trailing,20)
                }
        }.foregroundStyle(Color.ink).background(.white)
            .task(id:ticket.digest) {
                let t = ticket
                let bytes = await Task.detached(priority:.userInitiated) { Self.read(t) }.value
                guard !Task.isCancelled else { return }
                data = bytes
                failed = bytes == nil
            }
    }
    nonisolated static func read(_ ticket:Ticket) -> Data? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath:ticket.url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber, size.intValue <= 32*1024*1024,
              let bytes = try? Data(contentsOf:ticket.url), Library.hash(bytes)==ticket.digest else { return nil }
        return bytes
    }
    private func icon(_ name:String,_ label:String,_ action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Image(systemName:name).font(.system(size:15,weight:.medium)).frame(width:34,height:34).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).help(label)
    }
}
