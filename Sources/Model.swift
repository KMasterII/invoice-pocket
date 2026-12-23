import SwiftUI
import AppKit

func money(_ cents: Int) -> String {
    let integer = String(cents/100)
    var digits = ""
    for (n,c) in integer.enumerated() {
        if n > 0 && (integer.count - n) % 3 == 0 { digits += "," }
        digits.append(c)
    }
    return digits + String(format:".%02d",cents%100)
}

enum Order: String, CaseIterable {
    case high = "金额从高到低", low = "金额从低到高", file = "按文件名", recent = "最近开票"
}
enum Panel: Identifiable {
    case login, info, sync(DownloadSummary), issues, error(String), range
    var id: String {
        switch self {case .login: return "login";case .info: return "info";case .sync: return "sync";case .issues:return "issues";case .error:return "error";case .range:return "range"}
    }
}

@MainActor final class Model: ObservableObject {
    @Published var stock = Stock()
    @Published var checked = Set<String>()
    @Published var query = ""
    @Published var order = Order.high
    @Published var loading = false
    @Published var progress = ""
    @Published var failure: String?
    @Published var panel: Panel?
    @Published var lastSummary: DownloadSummary?
    enum Update: String { case automatic = "自动同步", manual = "手动同步" }
    @Published private(set) var lastUpdate: Update = .automatic
    @Published private(set) var completedAt: Date?
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var watching = false
    private let library: Library
    init(library: Library) { self.library = library }
    private var monitor: Task<Void,Never>?
    private var lastSignature: [String:String]?
    deinit { monitor?.cancel(); pending?.cancel(); watcher?.cancel() }
    func dragURLs(for t: Ticket) -> [URL] {
        if !checked.contains(t.id) { return [t.url] }
        // Never drag a selected but currently filtered-out PDF unexpectedly.
        return visible.filter { checked.contains($0.id) }.map(\.url)
    }
    private var watcher: DispatchSourceFileSystemObject?
    private var deferredRefresh = false
    private var pending: Task<Void,Never>?
    var folder: URL { library.folder }
    var syncing: Bool { !progress.isEmpty }
    var busy: Bool { loading || syncing }
    var selection: [Ticket] { stock.tickets.filter { checked.contains($0.id) } }
    var selectedCents: Int { selection.reduce(0) { $0 + $1.invoice.cents } }
    var visible: [Ticket] {
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let matches = q.isEmpty ? stock.tickets : stock.tickets.filter { t in
            [t.invoice.seller,t.invoice.number,t.invoice.date,t.url.lastPathComponent,money(t.invoice.cents),money(t.invoice.cents).replacingOccurrences(of:",",with:"")].contains { $0.localizedCaseInsensitiveContains(q) }
        }
        switch order {
        case .recent: return matches
        case .file: return matches.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
        case .high: return matches.sorted { $0.invoice.cents > $1.invoice.cents }
        case .low: return matches.sorted { $0.invoice.cents < $1.invoice.cents }
        }
    }
    func toggle(_ t: Ticket) {
        if !checked.insert(t.id).inserted { checked.remove(t.id) }
    }
    func toggleAll() {
        let matches = Set(visible.map(\.id))
        if matches.isSubset(of:checked) { checked.subtract(matches) } else { checked.formUnion(matches) }
    }
    func reveal(_ tickets: [Ticket]) {
        let urls = tickets.map(\.url).filter { FileManager.default.fileExists(atPath:$0.path) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        if urls.count != tickets.count { refresh() }
    }
    func showFolder() {
        if !NSWorkspace.shared.open(folder) { panel = .error("无法打开文件夹。请检查本机存储权限。") }
    }
    func open(_ t: Ticket) {
        guard NSWorkspace.shared.open(t.url) else { refresh(); return }
    }
    // A directory event can be lost (e.g. an in-place file edit or a
    // replaced directory). Check cheap metadata occasionally as a fallback.
    nonisolated static func signature(_ folder: URL) -> [String:String]? {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys:[.fileSizeKey,.contentModificationDateKey],options:.skipsHiddenFiles)
        else { return nil }
        var result = [String:String]()
        for url in urls where url.pathExtension.lowercased() == "pdf" {
            guard let meta = try? url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]) else { return nil }
            result[url.lastPathComponent] = "\(meta.fileSize ?? -1):\(meta.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return result
    }
    private func watch() {
        if monitor == nil {
            let dir = folder
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds:20_000_000_000) } catch { return }
                    guard let self else { return }
                    if self.busy { continue }
                    let current = await Task.detached(priority:.utility) { Self.signature(dir) }.value
                    if !self.watching || self.failure != nil || current != self.lastSignature {
                        self.scheduleRefresh()
                    }
                }
            }
        }
        if watcher != nil { return }
        let fd = Darwin.open(folder.path,O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete,.revoke,.extend,.attrib],queue:.main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if let data = self.watcher?.data, !data.intersection([.rename,.delete,.revoke]).isEmpty {
                self.watcher?.cancel()
                self.watcher = nil
                self.watching = false
            }
            self.scheduleRefresh()
        }
        source.setCancelHandler { close(fd) }
        watcher = source
        source.resume()
        watching = true
    }
    func scheduleRefresh() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds:500_000_000)
            if !Task.isCancelled { self?.refresh() }
        }
    }
    func apply(_ value: Stock, origin: Update = .automatic, signature: [String:String]? = nil) {
        lastUpdate = origin
        completedAt = Date()
        lastSignature = signature
        if value.issues.isEmpty { lastSuccess = completedAt }
        stock = value
        checked.formIntersection(value.tickets.map(\.id))
        failure = nil
    }
    private func finished() {
        loading = false
        progress = ""
        if deferredRefresh { deferredRefresh = false; scheduleRefresh() }
    }
    func manualRefresh() { refresh(.manual) }
    func refresh(_ origin: Update = .automatic) {
        guard !busy else { deferredRefresh = true; return }
        pending?.cancel()
        lastUpdate = origin
        loading = true
        do { try library.prepare() } catch { failure = "无法打开本机发票目录"; finished(); return }
        watch()
        let lib = library
        Task {
            do {
                let pair = try await Task.detached(priority:.userInitiated) {
                    let initial = Self.signature(lib.folder)
                    return (try lib.refresh(), initial)
                }.value
                apply(pair.0,origin:origin,signature:pair.1)
            }
            catch {
                completedAt = Date()
                failure = error.localizedDescription
                stock = Stock()
                checked.removeAll()
            }
            finished()
        }
    }
    func download(address: String, code: String, includeRead: Bool) {
        guard !busy else { return }
        guard let url = Bundle.main.url(forResource:"mail",withExtension:"py") else {
            panel = .error("缺少邮箱组件，请检查 App 安装。"); return
        }
        progress = "正在检查库存"
        let lib = library
        let status: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor [weak self] in if self?.syncing == true { self?.progress = text } }
        }
        Task {
            do {
                let result = try await Task.detached(priority:.userInitiated) {
                    try Mail.download(to:lib,script:url,address:address,code:code,includeRead:includeRead,progress:status)
                }.value
                let signature = await Task.detached(priority:.utility) { Self.signature(lib.folder) }.value
                apply(result.0,signature:signature)
                watch()
                lastSummary = result.1
                panel = .sync(result.1)
                if !result.1.names.isEmpty { query = ""; order = .recent }
            } catch { panel = .error(error.localizedDescription) }
            finished()
        }
    }
}
