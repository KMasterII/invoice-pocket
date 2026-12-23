import Foundation

@main enum LocalTests {
    static func main() throws {
        let code = String(repeating: "A", count: 18)
        let profile = BuyerProfile(name: "示例单位", taxID: code.lowercased())!
        precondition(BuyerProfile(name: "", taxID: code) == nil)
        precondition(BuyerProfile(name: "示例单位", taxID: "short") == nil)
        precondition(BuyerProfile(name: "示例单位", taxID: ".*" + code) == nil)
        precondition(profile.matches(buyer: "名称 示例单位 统一社会信用代码：" + code, seller: "示例商店"))
        precondition(!profile.matches(buyer: "名称 另一单位 统一社会信用代码：" + code, seller: "示例商店"))
        precondition(!profile.matches(buyer: "名称 示例单位 统一社会信用代码：" + code, seller: code))
        precondition(!profile.matches(buyer: "名称 示例单位 统一社会信用代码：B" + code, seller: "示例商店"))
        let other = BuyerProfile(name: "另一单位", taxID: code)!
        precondition(Library.local(for: profile).folder != Library.local(for: other).folder)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = Library(folder: root.appendingPathComponent("PDF"), support: root, profile: profile)
        try local.prepare()
        let empty = try local.refresh()
        precondition(empty.tickets.isEmpty && empty.cents == 0)
        let mock = root.appendingPathComponent("fake.py")
        try """
        import json, sys
        supplied = json.load(sys.stdin)
        assert supplied == ["test@example.invalid", "x" * 16]
        assert len(sys.argv) == 2
        print(json.dumps(dict(scanned=1, matched=0, files=[], notices=[], duplicates=0)))
        """.write(to: mock, atomically: true, encoding: .utf8)
        let result = try Mail.download(to: local, script: mock, address: "test@example.invalid",
                                        code: String(repeating:"x", count:16), includeRead: false) { _ in }
        precondition(result.1.scanned == 1 && result.0.tickets.isEmpty)
        print("PASS: buyer matching, separate storage, empty ledger and offline mail transport")
    }
}
