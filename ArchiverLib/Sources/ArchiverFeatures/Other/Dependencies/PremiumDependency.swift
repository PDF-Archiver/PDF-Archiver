//
//  PremiumDependency.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 06.09.26.
//

import ArchiverModels
import ComposableArchitecture
import Logging
import StoreKit

@DependencyClient
struct PremiumDependency: Sendable {
    /// One pass over `Transaction.currentEntitlements`; never returns `.loading`.
    var currentStatus: @Sendable () async -> PremiumStatus = { .inactive }
    /// Yields once per `Transaction.updates` delivery, after the verified transaction was finished.
    /// The receiver re-evaluates `currentStatus`; the stream carries no status of its own.
    var transactionUpdates: @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } }
}

extension PremiumDependency: TestDependencyKey {
    static let previewValue = Self(
        currentStatus: { .active },
        transactionUpdates: { AsyncStream { _ in } }
    )

    static let testValue = Self()
}

extension PremiumDependency: DependencyKey {
    static let liveValue = PremiumDependency(
        currentStatus: {
            var seen = 0
            var grantedBy: String?
            for await result in Transaction.currentEntitlements {
                seen += 1
                switch result {
                case .unverified(let transaction, let error):
                    var metadata = IAPLog.metadata(for: transaction, verified: false)
                    metadata["error"] = "\(LogRedact.describe(error))"
                    metadata["grantsPremium"] = "false"
                    Logger.inAppPurchase.error("Transaction is unverified", metadata: metadata)

                case .verified(let transaction):
                    let grants = PremiumProduct.grantsPremium(productType: transaction.productType,
                                                              productID: transaction.productID,
                                                              subscriptionGroupID: transaction.subscriptionGroupID,
                                                              revocationDate: transaction.revocationDate)
                    var metadata = IAPLog.metadata(for: transaction, verified: true)
                    metadata["grantsPremium"] = "\(grants)"
                    Logger.inAppPurchase.notice("Current entitlement", metadata: metadata)
                    if grants, grantedBy == nil { grantedBy = transaction.productID }
                }
            }
            let status: PremiumStatus = grantedBy == nil ? .inactive : .active
            Logger.inAppPurchase.notice("Premium status evaluated", metadata: [
                "status": "\(status.rawValue)",
                "entitlementCount": "\(seen)",
                "grantedBy": "\(grantedBy ?? "none")"
            ])
            // Not awaited: the status gates the UI and must not wait for a second StoreKit query.
            Task { await IAPLog.logSubscriptionStatusOncePerLaunch() }
            return status
        },
        transactionUpdates: {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            let task = Task {
                await IAPLog.logEnvironment()
                for await result in Transaction.updates {
                    IAPLog.logTransaction("Transaction update received", result)
                    switch result {
                    case .verified(let transaction):
                        // Every renewal and every same-device purchase arrives here and must be
                        // finished, or StoreKit keeps redelivering it.
                        await transaction.finish()
                        Logger.inAppPurchase.notice("Transaction update finished", metadata: [
                            "transactionId": "\(transaction.id)",
                            "productId": "\(transaction.productID)"
                        ])

                    case .unverified:
                        // Already logged at error by `logTransaction`; unverified ones stay unfinished.
                        break
                    }
                    continuation.yield()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
            return stream
        }
    )
}

extension DependencyValues {
    var premium: PremiumDependency {
        get { self[PremiumDependency.self] }
        set { self[PremiumDependency.self] = newValue }
    }
}
