import Foundation

enum Mail {
    static func download(to library: Library, script: URL, address: String, code: String, includeRead: Bool,
                         progress: @escaping @Sendable (String) -> Void) throws -> (Stock,DownloadSummary) {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("InvoicePocket-\(UUID().uuidString)", isDirectory:true)
        try fm.createDirectory(at: stage, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:stage) }
        // Persist the old inventory before scanning the inbox. A user may move a
        // ticket out in Finder while the network operation is in progress.
        _ = try library.refresh()
        progress(includeRead ? "正在检查收件箱" : "正在检查未读邮件")
        let task = Process()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        task.arguments = ["-I","-B",script.path,stage.path] + (includeRead ? ["--include-read"] : [])
        task.environment = ["HOME":fm.homeDirectoryForCurrentUser.path, "PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "LANG":"en_US.UTF-8"]
        let credentials = try JSONEncoder().encode([address,code])
        guard credentials.count <= 512 else { throw PocketError("请检查邮箱地址和授权码。") }
        let input = Pipe()
        task.standardInput = input
        try input.fileHandleForWriting.write(contentsOf: credentials)
        try input.fileHandleForWriting.close()
        task.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+300,execute:timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        timeout.cancel()
        guard let report = try? JSONDecoder().decode(MailBatch.self,from:data) else {
            throw PocketError(task.terminationReason == .uncaughtSignal ? "本次同步超时，未写入发票。" : "无法运行邮箱组件。请检查系统 Python 3。")
        }
        if let error = report.error, !error.isEmpty { throw PocketError(error) }
        guard task.terminationStatus == 0 else { throw PocketError("邮箱组件意外退出。") }
        return try library.importBatch(report,from:stage) { current, total in
            progress("核对附件 \(current) / \(total)")
        }
    }
}
