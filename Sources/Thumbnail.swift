import SwiftUI
import AppKit
import CoreGraphics

// Render only the first page of visible tickets and keep it in memory. The
// content digest survives a rename and changes if a PDF is replaced in place.
actor PaperCache {
    static let shared = PaperCache()
    private let cache = NSCache<NSString,CGImage>()
    init() { cache.totalCostLimit = 32 * 1024 * 1024 }
    func page(_ t: Ticket) -> CGImage? {
        if Task.isCancelled { return nil }
        let key = t.digest as NSString
        if let image = cache.object(forKey:key) { return image }
        guard let image = Self.render(t) else { return nil }
        cache.setObject(image,forKey:key,cost:image.bytesPerRow*image.height)
        return image
    }
    nonisolated static func render(_ t: Ticket) -> CGImage? {
        autoreleasepool {
            guard let raw = try? Data(contentsOf:t.url), Library.hash(raw)==t.digest,
                  let provider = CGDataProvider(data:raw as CFData), let pdf = CGPDFDocument(provider),
                  let page = pdf.page(at:1) else { return nil }
            let width = 460, height = 302
            let rect = CGRect(x:0,y:0,width:width,height:height)
            guard let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            ctx.setFillColor(gray:1,alpha:1)
            ctx.fill(rect)
            ctx.interpolationQuality = .high
            ctx.concatenate(page.getDrawingTransform(.cropBox,rect:rect,rotate:0,preserveAspectRatio:true))
            ctx.clip(to:page.getBoxRect(.cropBox))
            ctx.drawPDFPage(page)
            return ctx.makeImage()
        }
    }
}

struct Thumbnail: View {
    let ticket: Ticket
    let selected: Bool
    let urls: [URL]
    let toggle: () -> Void
    let preview: () -> Void
    let open: () -> Void
    let reveal: () -> Void
    let rescan: () -> Void
    let snapshot: Bool
    @State private var picture: CGImage?
    @State private var hover = false
    @Environment(\.accessibilityDifferentiateWithoutColor) private var explicitSelection

    var body: some View {
        VStack(spacing:0) {
            Color.white.aspectRatio(1.54,contentMode:.fit)
                .overlay {
                    if let page = snapshot ? PaperCache.render(ticket) : picture {
                        Image(decorative:page,scale:2).resizable().interpolation(.high).scaledToFit()
                    } else {
                        Image(systemName:"doc.text").foregroundStyle(Color.quiet)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius:5))
                .overlay {
                    if !snapshot {
                        FileDragSurface(urls:urls,onClick:toggle,onOpen:open,onEnded:rescan)
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                }
                .help("空格预览 · 拖到访达 · 双击打开原票 · "+ticket.url.lastPathComponent)
                .accessibilityHidden(true)
            Button(action:toggle) {
                HStack(spacing:5) {
                    Mark(on:selected).frame(width:18)
                    Text("¥"+money(ticket.invoice.cents))
                        .font(.system(size:15,weight:.semibold,design:.rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength:0)
                    if hover || explicitSelection {
                        Image(systemName:"hand.draw").font(.system(size:12)).accessibilityHidden(true)
                    }
                }.foregroundStyle(selected ? Color.actionInk : Color.ink)
                    .padding(.horizontal,1).frame(height:36).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("\(ticket.url.lastPathComponent)，金额 \(money(ticket.invoice.cents)) 元")
                .accessibilityValue(selected ? "已选" : "未选")
                .accessibilityAction(named:Text("快速预览"),preview)
                .accessibilityAction(named:Text("打开原票"),open)
                .accessibilityAction(named:Text("在访达中显示"),reveal)
        }
        .padding(.horizontal,10).padding(.top,10)
        .background(selected ? Color.selected : hover ? Color.hover : Color.fog,in:RoundedRectangle(cornerRadius:13))
        .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(selected ? Color.action : hover ? Color.border : .clear,lineWidth:selected ? 2 : 1).allowsHitTesting(false))
        .onHover { hover = $0 }
        .contextMenu {
            Button("快速预览",action:preview)
            Button("打开 PDF",action:open)
            Button("在访达中显示",action:reveal)
            Button("复制发票号码") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ticket.id,forType:.string)
            }
        }
        .task(id:ticket.digest) {
            guard !snapshot else { return }
            picture = nil
            let value = await PaperCache.shared.page(ticket)
            if !Task.isCancelled { picture = value }
        }
    }
}
