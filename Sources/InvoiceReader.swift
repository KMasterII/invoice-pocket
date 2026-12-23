import Foundation
import ImageIO
import PDFKit
import Vision

struct ParsedInvoice: Codable, Equatable, Sendable {
    let number: String
    let cents: Int
    let date: String
    let seller: String
    let buyerID: String
    let isImage: Bool
}

/// Accept complete, single-page Chinese digital invoices. The QR payload alone is
/// insufficient: the buyer column, printed number and total must agree as well.
enum InvoiceReader {

    enum Failure: LocalizedError {
        case unreadable, tooLarge, pageCount, missingCode, malformed, notInvoice
        case wrongBuyer, red, inconsistent, missingSeller, conversion

        var errorDescription: String? {
            switch self {
            case .unreadable: return "文件无法读取，支持 PDF、PNG 和 JPEG"
            case .tooLarge: return "文件或图片过大，请单独核对"
            case .pageCount: return "多页或空白文件，请按单张发票核对"
            case .missingCode: return "未识别到发票二维码，可能是小票或开票链接"
            case .malformed: return "无法确认发票号码、日期或金额"
            case .notInvoice: return "缺少完整发票票面，不能仅凭二维码入库"
            case .wrongBuyer: return "购方抬头或税号不符，或无法识别"
            case .red: return "红字、冲销、作废或非正金额发票不能计入可用金额"
            case .inconsistent: return "票面与二维码不一致，或票面金额无法确认"
            case .missingSeller: return "无法识别销售方名称，请核对原票"
            case .conversion: return "图片未能完整转成 PDF"
            }
        }
    }

    static func parse(_ url: URL, profile: BuyerProfile) throws -> ParsedInvoice {
        try autoreleasepool {
            let data = try fileData(url)
            let raster: CGImage
            var textLayer: PageText?
            var imageOrigin = true

            if data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil {
                guard let doc = PDFDocument(data: data), !doc.isLocked else { throw Failure.unreadable }
                guard doc.pageCount == 1, let page = doc.page(at: 0) else { throw Failure.pageCount }
                raster = try render(page)
                let text = page.string ?? ""
                if text.count > 64_000 { throw Failure.tooLarge }
                if !text.isEmpty {
                    let box = page.bounds(for: .cropBox)
                    let side = CGRect(x: box.minX, y: box.minY + box.height * 0.625,
                                      width: box.width * 0.5, height: box.height * 0.18)
                    textLayer = PageText(full: text,
                        buyer: page.selection(for: side)?.string ?? "",
                        seller: page.selection(for: side.offsetBy(dx: side.width, dy: 0))?.string ?? "")
                }
                // Some native PDFs lack a readable text layer too. OCR use alone
                // doesn't mean this was a photo converted by the application.
                let creator = doc.documentAttributes?[PDFDocumentAttribute.creatorAttribute] as? String ?? ""
                let producer = doc.documentAttributes?[PDFDocumentAttribute.producerAttribute] as? String ?? ""
                imageOrigin = text.isEmpty && (creator == imageCreator || producer.hasPrefix("ReportLab"))
            } else {
                raster = try image(data)
            }

            let code = try readCode(raster)
            if let layer = textLayer {
                do { return try verify(layer, code, imageOrigin, profile) }
                catch Failure.red { throw Failure.red }
                catch Failure.inconsistent { throw Failure.inconsistent }
                catch {
                    // If PDFKit cannot read the page layout, check visible pixels.
                }
            }
            do { return try verify(recognize(raster), code, imageOrigin, profile) }
            catch Failure.red { throw Failure.red }
            catch {
                // Small screenshot text can make Q/O ambiguous. Re-read the
                // pixels at another scale, never "fix" a tax ID by guessing.
                guard let retry = alternateScale(raster),
                      let invoice = try? verify(recognize(retry), code, imageOrigin, profile) else { throw error }
                return invoice
            }
        }
    }

    private static let imageCreator = "InvoicePocket – Image"

    /// Embed the entire upright image, preserving its aspect ratio and all margins.
    /// The destination must be unused, even when two amounts coincide.
    static func makePDF(from imageURL: URL, to destination: URL) throws {
        try autoreleasepool {
            let source = try image(fileData(imageURL))
            let scale = min(595.28 / CGFloat(source.width), 841.89 / CGFloat(source.height))
            var box = CGRect(x: 0, y: 0, width: CGFloat(source.width) * scale,
                             height: CGFloat(source.height) * scale)
            let bytes = NSMutableData()
            let metadata = [kCGPDFContextCreator: imageCreator] as CFDictionary
            guard let sink = CGDataConsumer(data: bytes as CFMutableData),
                  let context = CGContext(consumer: sink, mediaBox: &box, metadata) else {
                throw Failure.conversion
            }
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(box)
            context.draw(source, in: box)
            context.endPDFPage()
            context.closePDF()
            guard PDFDocument(data: bytes as Data)?.pageCount == 1 else { throw Failure.conversion }
            try (bytes as Data).write(to: destination, options: .withoutOverwriting)
        }
    }

    private static func fileData(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Failure.unreadable }
        let maxSize = 60 * 1024 * 1024
        guard let size = info.fileSize, size <= maxSize else { throw Failure.tooLarge }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    private static func image(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              ["public.jpeg", "public.png"].contains(type),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { throw Failure.unreadable }
        guard w > 0, h > 0, max(w, h) <= 16000, w * h <= 40_000_000 else { throw Failure.tooLarge }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(w, h), 5000)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            throw Failure.unreadable
        }
        return image
    }

    private static func render(_ page: PDFPage) throws -> CGImage {
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width.isFinite, bounds.height.isFinite,
              bounds.width >= 1, bounds.height >= 1, bounds.width < 20000, bounds.height < 20000 else {
            throw Failure.unreadable
        }
        let scale = min(1300 / bounds.width, 3300 / bounds.height)
        let width = Int((scale * bounds.width).rounded()), height = Int(scale * bounds.height)
        guard width >= 120, height >= 100,
              let context = CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.unreadable }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { throw Failure.unreadable }
        return image
    }

    private static func alternateScale(_ source: CGImage) -> CGImage? {
        let scale = min(1600.0 / Double(source.width), 3800.0 / Double(source.height))
        let w = Int(Double(source.width) * scale), h = Int(Double(source.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private struct Code {
        let number: String
        let cents: Int
        let date: String
    }

    private static func readCode(_ image: CGImage) throws -> Code {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let values = Set((request.results ?? []).compactMap(\.payloadStringValue).filter {
            $0.hasPrefix("01,32,") || $0.hasPrefix("01,31,")
        })
        guard let value = values.first else { throw Failure.missingCode }
        let fields = value.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard values.count == 1, fields.count >= 6,
              fields[3].range(of: #"^[0-9]{20}$"#, options: .regularExpression) != nil,
              fields[5].range(of: #"^[0-9]{8}$"#, options: .regularExpression) != nil else {
            throw Failure.malformed
        }
        if fields[4].hasPrefix("-") { throw Failure.red }
        guard let cents = amount(fields[4]) else { throw Failure.malformed }
        guard cents > 0 else { throw Failure.red }
        let rawDate = fields[5]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: Int(rawDate.prefix(4)),
                                        month: Int(rawDate.dropFirst(4).prefix(2)),
                                        day: Int(rawDate.suffix(2)))
        guard components.isValidDate(in: calendar) else { throw Failure.malformed }
        return Code(number: fields[3], cents: cents,
                    date: "\(rawDate.prefix(4))-\(rawDate.dropFirst(4).prefix(2))-\(rawDate.suffix(2))")
    }

    private static func amount(_ text: String) -> Int? {
        guard text.range(of: #"^[0-9]{1,10}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil else { return nil }
        let fields = text.components(separatedBy: ".")
        guard let yuan = Int(fields[0]) else { return nil }
        let fraction = fields.count == 2 ? fields[1] : ""
        guard let fen = Int((fraction + "00").prefix(2)) else { return nil }
        return yuan * 100 + fen
    }

    private struct PageText {
        let full: String
        let buyer: String
        let seller: String
    }

    private static func recognize(_ image: CGImage) throws -> PageText {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "en-US"]
        req.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([req])
        var full = "", left = "", right = ""
        for observation in req.results ?? [] {
            guard let text = observation.topCandidates(1).first?.string else { continue }
            full += text + "\n"
            if observation.boundingBox.minX < 0.48 { left += text + "\n" }
            else { right += text + "\n" }
        }
        return PageText(full: full, buyer: left, seller: right)
    }

    private static func verify(_ page: PageText, _ code: Code, _ image: Bool, _ profile: BuyerProfile) throws -> ParsedInvoice {
        let all = page.full.filter { !$0.isWhitespace }
        guard !["红字发票", "红字信息", "已冲红", "红冲", "作废", "冲销"].contains(where: all.contains) else {
            throw Failure.red
        }
        guard all.contains("发票"), all.contains("开票日期"),
              all.contains("价税合计"), all.contains("小写") else { throw Failure.notInvoice }
        guard profile.matches(buyer: page.buyer, seller: page.seller) else { throw Failure.wrongBuyer }

        // Different invoice generators place the currency sign and the 小写
        // label on either side of the total. Ignore unrelated line-item amounts.
        let date = code.date.split(separator: "-")
        let printedDate = "\(date[0])年0?\(Int(date[1]) ?? 0)月0?\(Int(date[2]) ?? 0)日"
        let decimal = "\(code.cents / 100)." + String(format: "%02d", code.cents % 100)
        let total = NSRegularExpression.escapedPattern(for: decimal)
        let label = #"[（(]?小写[）)]?[:：]?"#
        let signed = #"[¥￥]?"# + total + #"(?![0-9])[¥￥]?"#
        let totalPattern = label + signed + "|(?<![0-9.−-])" + signed + label
        let normalized = all.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "，", with: "")
        guard all.contains(code.number),
              all.range(of: printedDate, options: .regularExpression) != nil,
              normalized.range(of: totalPattern, options: .regularExpression) != nil else {
            throw Failure.inconsistent
        }

        let sellerLines = page.seller.components(separatedBy: .newlines).map {
            $0.filter { !$0.isWhitespace }
                .replacingOccurrences(of: #"^.*?名称[：:]"#, with: "", options: .regularExpression)
                .components(separatedBy: "统一社会信用").first ?? ""
        }
        guard let seller = sellerLines.first(where: {
            $0.count >= 3 && $0.count <= 100 && $0 != "销售方信息" &&
            $0.range(of: #"[\p{Han}]{2}"#, options: .regularExpression) != nil &&
            !$0.contains("识别号") && !$0.contains("发票") && !$0.contains("日期")
        }) else { throw Failure.missingSeller }

        return ParsedInvoice(number: code.number, cents: code.cents, date: code.date,
                             seller: seller, buyerID: profile.taxID, isImage: image)
    }
}
