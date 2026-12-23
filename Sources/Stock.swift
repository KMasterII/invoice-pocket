import Foundation
import CryptoKit
import Darwin

struct PocketError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Ticket: Identifiable, Sendable {
    let url: URL
    let invoice: ParsedInvoice
    let digest: String
    var id: String { invoice.number }
}
struct Stock: Sendable {
    var tickets: [Ticket] = []
    var issues: [String] = []
    var lastSync: Date?
    var cents: Int { tickets.reduce(0) { $0 + $1.invoice.cents } }
}

struct MailBatch: Decodable, Sendable {
    var error: String?
    var scanned: Int
    var matched: Int
    var files: [String]
    var notices: [String]
    var duplicates: Int
    var sources: [String:String]?
}

struct DownloadSummary: Identifiable, Sendable {
    let id = UUID()
    var scanned = 0
    var matched = 0
    var names: [String] = []
    var addedCents = 0
    var inStock = 0
    var removed = 0
    var repeated = 0
    var notes: [String] = []
    var failure: String?
}

private struct Ledger: Codable {
    var version = 1
    // Content fingerprints cache the current folder. Once a file is gone, only
    // a hash of the invoice number is required to prevent a future re-import.
    var numbers: Set<String> = []
    var current: [String:ParsedInvoice] = [:]
    var lastSync: Date?
}

struct Library: Sendable {
    let folder: URL
    let support: URL
    let profile: BuyerProfile
    static func local(for profile: BuyerProfile) -> Library {
        let key = Self.hash(Data((profile.name + "\n" + profile.taxID).utf8))
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.kmasterii.invoicepocket", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
        return Library(folder: base.appendingPathComponent("可用发票", isDirectory: true), support: base, profile: profile)
    }
    func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        try checkFolder()
    }
    private var ledgerURL: URL { support.appendingPathComponent("inventory-v1.json") }
    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined()
    }
    private func key(_ inv: ParsedInvoice) -> String { Self.hash(Data(inv.number.utf8)) }
    private func lock<T>(_ block: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        let fd = open(support.appendingPathComponent("inventory.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw PocketError("无法打开本机库存记录。请检查文件权限。") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw PocketError("库存正在更新，请稍后刷新。") }
        return try block()
    }
    private func load() throws -> Ledger {
        do {
            let ledger = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf:ledgerURL))
            guard ledger.version == 1 else { throw PocketError("记录版本不匹配。") }
            return ledger
        } catch CocoaError.fileReadNoSuchFile { return Ledger() }
        catch { throw PocketError("无法读取历史票号，为避免重新下载旧票，已暂停导入。请检查本机库存记录。") }
    }
    private func save(_ ledger: Ledger) throws {
        try JSONEncoder().encode(ledger).write(to: ledgerURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath:ledgerURL.path)
    }
    private func checkFolder() throws {
        let rv = try? folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard rv?.isDirectory == true, rv?.isSymbolicLink != true else {
            throw PocketError("无法访问「可用发票」。请确认文件夹路径和访问权限。")
        }
    }
    private func inspect(_ ledger: inout Ledger) throws -> Stock {
        try checkFolder()
        var result = Stock(lastSync:ledger.lastSync)
        var active = Set<String>()
        var cache = [String:ParsedInvoice]()
        let urls = try FileManager.default.contentsOfDirectory(at:folder,
            includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey],options:[.skipsHiddenFiles])
        for url in urls.filter({ $0.pathExtension.lowercased() == "pdf" }).sorted(by:{ $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            do {
                let v = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                guard v.isRegularFile == true, v.isSymbolicLink != true, (v.fileSize ?? 0) <= 32*1024*1024 else {
                    throw PocketError("请核实文件类型或大小")
                }
                let digest = Self.hash(try Data(contentsOf:url))
                let inv = try ledger.current[digest] ?? InvoiceReader.parse(url, profile: profile)
                guard inv.cents > 0 else { throw PocketError("金额需核对") }
                ledger.numbers.insert(key(inv))
                cache[digest] = inv
                if active.insert(inv.number).inserted {
                    result.tickets.append(Ticket(url:url,invoice:inv,digest:digest))
                } else {
                    result.issues.append("\(url.lastPathComponent) · 相同票号只计一次")
                }
            } catch { result.issues.append("\(url.lastPathComponent) · \(error.localizedDescription)") }
        }
        ledger.current = cache
        result.tickets.sort {
            if $0.invoice.date != $1.invoice.date { return $0.invoice.date > $1.invoice.date }
            if $0.invoice.cents != $1.invoice.cents { return $0.invoice.cents > $1.invoice.cents }
            return $0.id < $1.id
        }
        return result
    }
    func refresh() throws -> Stock {
        try lock {
            var ledger = try load()
            let stock = try inspect(&ledger)
            try save(ledger)
            return stock
        }
    }

    // Exclusive writes and no user-provided paths. The folder is the source of
    // truth for inventory. We never delete, move or overwrite an invoice here.
    private func install(_ pdf: Data, amount: Int) throws -> String {
        try checkFolder()
        for idx in 1...10000 {
            let name = "\(amount/100)元" + (idx == 1 ? "" : " (\(idx))") + ".pdf"
            let url = folder.appendingPathComponent(name)
            do {
                try pdf.write(to:url,options:.withoutOverwriting)
                return name
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw PocketError("同名文件太多，无法分配文件名。")
    }

    func importBatch(_ batch: MailBatch, from staging: URL, progress: (Int,Int) -> Void = {_,_ in}) throws -> (Stock,DownloadSummary) {
        if let error = batch.error, !error.isEmpty { throw PocketError(error) }
        return try lock {
            var ledger = try load()
            let start = try inspect(&ledger)
            try save(ledger)
            var summary = DownloadSummary(scanned:batch.scanned, matched:batch.matched, repeated:batch.duplicates, notes:batch.notices)
            let here = Set(start.tickets.map(\.id))
            var justAdded = Set<String>()
            let files = batch.files.sorted { $0.hasSuffix(".pdf") && !$1.hasSuffix(".pdf") }
            for (idx,name) in files.enumerated() {
                progress(idx+1,files.count)
                let label = batch.sources?[name] ?? "附件 \(idx+1)"
                guard name.range(of: #"^[0-9a-f]{64}\.(pdf|png|jpg|jpeg)$"#, options:.regularExpression) != nil else {
                    summary.notes.append(label+" · 非法文件名"); continue
                }
                let file = staging.appendingPathComponent(name)
                let inv: ParsedInvoice
                let pdf: Data
                do {
                    let rv = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                    guard rv.isRegularFile == true, rv.isSymbolicLink != true, (rv.fileSize ?? 0) < 32*1024*1024 else { throw PocketError("附件格式或大小不支持") }
                    let original = try Data(contentsOf:file)
                    let digest = Self.hash(original)
                    guard digest == file.deletingPathExtension().lastPathComponent else { throw PocketError("附件校验失败") }
                    inv = try ledger.current[digest] ?? InvoiceReader.parse(file, profile: profile)
                    guard inv.cents > 0 else { throw PocketError("金额需核对") }
                    if justAdded.contains(inv.number) { summary.repeated += 1; continue }
                    if here.contains(inv.number) { summary.inStock += 1; continue }
                    if ledger.numbers.contains(key(inv)) { summary.removed += 1; continue }
                    if file.pathExtension == "pdf" {
                        pdf = original
                    } else {
                        let output = staging.appendingPathComponent(UUID().uuidString+".pdf")
                        try InvoiceReader.makePDF(from:file,to:output)
                        let check = try InvoiceReader.parse(output, profile: profile)
                        guard check.number == inv.number && check.cents == inv.cents else { throw PocketError("图片转 PDF 校验失败") }
                        pdf = try Data(contentsOf:output)
                    }
                } catch {
                    summary.notes.append(label+" · "+error.localizedDescription)
                    continue
                }
                do {
                    let saved = try install(pdf,amount:inv.cents)
                    justAdded.insert(inv.number)
                    summary.names.append(saved)
                    summary.addedCents += inv.cents
                    ledger.numbers.insert(key(inv))
                    ledger.current[Self.hash(pdf)] = inv
                    try save(ledger)
                } catch {
                    summary.failure = "写入中断，已保留成功下载的文件。"+error.localizedDescription
                    break
                }
            }
            if summary.failure == nil { ledger.lastSync = Date() }
            let end = try inspect(&ledger)
            try save(ledger)
            return (end,summary)
        }
    }
}
