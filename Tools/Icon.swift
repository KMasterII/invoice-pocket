// swift Tools/Icon.swift /path/to/AppIcon.icns
// The sibling PNG is a 512 × 512 preview. Rendering does not start an application.
import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

private enum Palette {
    static let surface = 0xffffff
    static let surfaceLow = 0xeff5ff
    static let shadow = 0x001c41
    static let pocket = 0x4285f4
    static let pocketEdge = 0x286ce0
    static let lining = 0x0b57d0
    static let clasp = 0x0842a0
    static let fastener = 0xf9ab00
    static let fastenerLight = 0xffd54e
    static let receipt = 0xe0ecff
    static let receiptEdge = 0xadcaff
    static let onReceipt = 0x0842a0
    static let onReceiptVariant = 0x6899df
    static let leftSlip = 0xea4335
    static let rightSlip = 0x34a853
}

private func ink(_ value: Int, _ alpha: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat((value >> $0) & 255) / 255 }
    return CGColor(colorSpace: rgb, components: channels + [alpha])!
}

private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: .init(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}

// Smooth tangent transitions at the corners, with the usual 100 pt icon inset.
private func tile() -> CGPath {
    let shape = CGMutablePath()
    shape.move(to: CGPoint(x: 392, y: 924))
    for i in 0..<4 {
        let turn = CGAffineTransform(translationX: 512, y: 512)
            .rotated(by: -.pi * CGFloat(i) / 2).translatedBy(x: -512, y: -512)
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x:x, y:y).applying(turn) }
        shape.addLine(to: pt(632, 924))
        shape.addCurve(to: pt(867, 867), control1: pt(773, 924), control2: pt(824, 910))
        shape.addCurve(to: pt(924, 632), control1: pt(910, 824), control2: pt(924, 773))
    }
    shape.closeSubpath()
    return shape
}

private func render(size: Int) -> CGImage {
    // Rasterize small renditions at 4× so the paper edge survives downsampling.
    let edge = min(1024, size * 4)
    func bitmap(_ px: Int) -> CGContext {
        CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
    let c = bitmap(edge)
    let scale = CGFloat(edge) / 1024
    c.scaleBy(x: scale, y: scale)
    func solid(_ shape: CGPath, _ color: CGColor) {
        c.addPath(shape); c.setFillColor(color); c.fillPath()
    }
    func line(_ shape: CGPath, _ color: CGColor, _ width: CGFloat) {
        c.addPath(shape); c.setStrokeColor(color); c.setLineWidth(width)
        c.setLineJoin(.round); c.strokePath()
    }
    func gradient(_ shape: CGPath, _ colors: [Int], drift: CGFloat = 0) {
        let g = CGGradient(colorsSpace: rgb, colors: colors.map { ink($0) } as CFArray, locations: nil)!
        let box = shape.boundingBoxOfPath
        c.saveGState(); c.addPath(shape); c.clip()
        c.drawLinearGradient(g, start: .init(x: box.midX - drift, y: box.maxY),
                             end: .init(x: box.midX + drift, y: box.minY),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }
    func shadow(_ shape: CGPath, dy: CGFloat, blur: CGFloat, opacity: CGFloat) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: dy * scale), blur: blur * scale,
                    color: ink(Palette.shadow, opacity))
        solid(shape, ink(Palette.shadow))
        c.restoreGState()
    }
    let base = tile()
    shadow(base, dy: -12, blur: 22, opacity: 0.28)
    gradient(base, [Palette.surface, Palette.surfaceLow])
    line(base, ink(Palette.shadow, 0.08), 2)

    // Tonal layers separate the back, the slips and the front of the wallet.
    let back = rect(222, 238, 580, 392, 69)
    shadow(back, dy: -14, blur: 24, opacity: 0.18)
    solid(back, ink(Palette.lining))

    func slip(_ color: Int, angle: CGFloat) {
        c.saveGState()
        c.translateBy(x: 512, y: 442)
        c.rotate(by: angle)
        solid(rect(-208, -94, 416, 388, 28), ink(color))
        c.restoreGState()
    }
    slip(Palette.leftSlip, angle: 0.285)
    slip(Palette.rightSlip, angle: -0.255)

    // A small tilt keeps the slip distinct from the horizontal edge of the wallet.
    c.saveGState()
    c.translateBy(x: 514,y: 552); c.rotate(by: 0.095); c.translateBy(x:-514,y:-552)
    let paper = CGMutablePath()
    let teeth = size < 64 ? 6 : 10
    let pitch = 394 / CGFloat(teeth)
    paper.move(to:.init(x:317,y:338))
    for n in 0..<teeth {
        let x = 317 + CGFloat(n) * pitch
        paper.addLine(to:.init(x:x,y:807))
        paper.addLine(to:.init(x:x + pitch / 2, y:size < 64 ? 778 : 788))
    }
    paper.addLine(to:.init(x:711,y:807)); paper.addLine(to:.init(x:711,y:338)); paper.closeSubpath()
    shadow(paper, dy: -5, blur: 12, opacity: 0.18)
    solid(paper, ink(Palette.receipt))
    line(paper, ink(Palette.receiptEdge), 3)
    let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size < 64 ? 228 : 211,nil)
    var char = UniChar(0x00A5), glyph = CGGlyph()
    CTFontGetGlyphsForCharacters(font,&char,&glyph,1)
    let yuan = CTFontCreatePathForGlyph(font,glyph,nil)!
    let bounds = yuan.boundingBoxOfPath
    var center = CGAffineTransform(translationX:514-bounds.midX, y:671-bounds.midY)
    solid(yuan.copy(using: &center)!, ink(Palette.onReceipt))
    if size >= 48 {
        for (index,width) in [CGFloat(246),178].enumerated() {
            solid(rect(514 - width/2, 544 - 38*CGFloat(index), width,15,7.5),ink(Palette.onReceiptVariant))
        }
    }
    c.restoreGState()

    // The original curved lip remains visible at dock and menu sizes.
    func flap(_ offset: CGFloat) -> CGPath {
        let path = CGMutablePath()
        func p(_ x: CGFloat,_ y: CGFloat) -> CGPoint { CGPoint(x:x,y:y+offset) }
        path.move(to:p(222,495))
        path.addCurve(to:p(294,522),control1:p(222,527),control2:p(247,540))
        path.addCurve(to:p(730,522),control1:p(457,447),control2:p(567,447))
        path.addCurve(to:p(802,495),control1:p(777,540),control2:p(802,527))
        path.addLine(to:p(802,305))
        path.addCurve(to:p(732,235),control1:p(802,259),control2:p(777,235))
        path.addLine(to:p(292,235))
        path.addCurve(to:p(222,305),control1:p(247,235),control2:p(222,259))
        path.closeSubpath()
        return path
    }
    let lip = flap(0)
    shadow(lip, dy: 6, blur: 10, opacity: 0.10)
    solid(flap(-6), ink(Palette.lining))
    gradient(lip, [Palette.pocket, Palette.pocketEdge], drift: 70)

    let tab = rect(669, 320, 147, 104, 48)
    solid(tab, ink(Palette.clasp))
    let diameter: CGFloat = size < 64 ? 64 : 50
    let stud = rect(721 - diameter/2, 372 - diameter/2, diameter, diameter, diameter/2)
    gradient(stud, [Palette.fastenerLight, Palette.fastener])
    let image = c.makeImage()!
    guard edge != size else { return image }
    let output = bitmap(size)
    output.interpolationQuality = .high
    output.draw(image,in:CGRect(x:0,y:0,width:size,height:size))
    return output.makeImage()!
}

private func writePNG(_ image: CGImage, at url: URL) throws {
    guard let file = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(file,image,nil)
    guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
}

private func generate(_ output: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: output.deletingLastPathComponent(),withIntermediateDirectories:true)
    let set = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString+".iconset")
    try fm.createDirectory(at:set,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer { try? fm.removeItem(at:set) }
    var cache = [Int:CGImage]()
    for n in [16,32,128,256,512] {
        for factor in 1...2 {
            let px = n*factor
            let image = cache[px] ?? render(size:px)
            cache[px]=image
            let name="icon_\(n)x\(n)"+(factor==2 ? "@2x" : "")+".png"
            try writePNG(image,at:set.appendingPathComponent(name))
        }
    }
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath:"/usr/bin/iconutil")
    iconutil.arguments=["-c","icns","-o",output.path,set.path]
    try iconutil.run(); iconutil.waitUntilExit()
    guard iconutil.terminationStatus==0 else { throw CocoaError(.fileWriteUnknown) }
    try writePNG(cache[512]!,at:output.deletingPathExtension().appendingPathExtension("png"))
}

guard CommandLine.arguments.count==2,CommandLine.arguments[1].hasSuffix(".icns") else {
    FileHandle.standardError.write(Data("Usage: swift Tools/Icon.swift /path/to/AppIcon.icns\n".utf8))
    exit(2)
}
try generate(URL(fileURLWithPath:CommandLine.arguments[1]))
