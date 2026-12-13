import ArchiverModels
import Diagnostics
import Foundation
import Logging
import StoreKit

/// Adds the current purchase state as a diagnostics chapter. The OS log section keeps only the
/// newest entries, so the lines logged at launch can be cut off; this chapter queries StoreKit
/// again when the report is created. Account identifiers are never read.
struct PurchasesReporter: DiagnosticsReporting {
    /// What the chapter shows, as plain values so the text can be built without StoreKit.
    struct Snapshot: Equatable, Sendable {
        var storefrontCountry: String?
        var entitlements: [Fields]
        var premiumStatus: String
        var grantedBy: String?
        var subscriptionStatuses: [Fields]
        var subscriptionStatusError: String?
    }

    typealias Fields = [String: String]

    func report() async -> DiagnosticsChapter {
        DiagnosticsChapter(title: "Purchases", diagnostics: Self.makeText(from: await Self.loadSnapshot()))
    }

    static func loadSnapshot() async -> Snapshot {
        var entitlements: [Fields] = []
        var grantedBy: String?
        for await result in Transaction.currentEntitlements {
            let transaction: Transaction
            let verified: Bool
            switch result {
            case .verified(let value):
                transaction = value
                verified = true

            case .unverified(let value, _):
                transaction = value
                verified = false
            }
            let grants = verified && PremiumProduct.grantsPremium(productType: transaction.productType,
                                                                  productID: transaction.productID,
                                                                  subscriptionGroupID: transaction.subscriptionGroupID,
                                                                  revocationDate: transaction.revocationDate)
            var fields = fields(from: IAPLog.metadata(for: transaction, verified: verified))
            fields["grantsPremium"] = "\(grants)"
            entitlements.append(fields)
            if grants, grantedBy == nil { grantedBy = transaction.productID }
        }

        var statuses: [Fields] = []
        var statusError: String?
        do {
            let loaded = try await Product.SubscriptionInfo.status(for: PremiumProduct.subscriptionGroupID)
            statuses = loaded.map { fields(from: IAPLog.metadata(for: $0)) }
        } catch {
            statusError = LogRedact.describe(error)
        }

        return Snapshot(storefrontCountry: await Storefront.current?.countryCode,
                        entitlements: entitlements,
                        premiumStatus: grantedBy == nil ? PremiumStatus.inactive.rawValue : PremiumStatus.active.rawValue,
                        grantedBy: grantedBy,
                        subscriptionStatuses: statuses,
                        subscriptionStatusError: statusError)
    }

    static func fields(from metadata: Logger.Metadata) -> Fields {
        metadata.mapValues { "\($0)" }
    }

    /// Pure formatting: one `key=value` line per field, keys sorted, so reports compare well.
    static func makeText(from snapshot: Snapshot) -> String {
        var lines = [
            "Storefront country: \(snapshot.storefrontCountry ?? "none")",
            "Premium status: \(snapshot.premiumStatus)",
            "Granted by: \(snapshot.grantedBy ?? "none")",
            "",
            "Current entitlements (\(snapshot.entitlements.count))"
        ]
        lines += block(snapshot.entitlements, emptyText: "none")
        lines += ["", "Subscription statuses (\(snapshot.subscriptionStatuses.count))"]
        if let error = snapshot.subscriptionStatusError {
            lines.append("Loading failed: \(error)")
        } else {
            lines += block(snapshot.subscriptionStatuses, emptyText: "none")
        }
        return lines.joined(separator: "\n")
    }

    private static func block(_ items: [Fields], emptyText: String) -> [String] {
        guard !items.isEmpty else { return [emptyText] }
        return items.enumerated().map { index, fields in
            let text = fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            return "#\(index + 1) \(text)"
        }
    }
}
