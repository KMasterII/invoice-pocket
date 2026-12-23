import Foundation

struct BuyerProfile: Equatable, Sendable {
    let name: String
    let taxID: String

    init?(name: String, taxID: String) {
        let clean = name.filter { !$0.isWhitespace }
        let code = taxID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard (2...160).contains(clean.count), (15...20).contains(code.utf8.count),
              code.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return nil }
        self.name = clean
        self.taxID = code
    }

    func matches(buyer: String, seller: String) -> Bool {
        let compact = buyer.filter { !$0.isWhitespace }
        let pattern = NSRegularExpression.escapedPattern(for: name) + #"(?=$|统一|购买|[0-9])"#
        return compact.contains("名称") && compact.range(of: pattern, options: .regularExpression) != nil
            && compact.range(of: "(?<![A-Z0-9])" + taxID + "(?![A-Z0-9])", options: .regularExpression) != nil
            && !seller.filter { !$0.isWhitespace }.contains(taxID)
    }
}
