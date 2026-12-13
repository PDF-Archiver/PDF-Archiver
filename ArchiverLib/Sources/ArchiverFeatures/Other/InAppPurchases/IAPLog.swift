//
//  IAPLog.swift
//  ArchiverLib
//

import ArchiverModels
import Foundation
import Logging
import StoreKit

/// Turns StoreKit values into stable log metadata, so a diagnostics report alone shows where an
/// entitlement came from. Logged at `notice`, which the session log of a release build keeps.
/// Account identifiers (`appAccountToken`, Apple ID) are deliberately never read.
enum IAPLog {
    // MARK: - Stable names

    static func ownershipName(_ ownership: Transaction.OwnershipType) -> String {
        switch ownership {
        case .purchased: return "purchased"
        case .familyShared: return "familyShared"
        default: return "unknown(\(ownership.rawValue))"
        }
    }

    static func environmentName(_ environment: AppStore.Environment) -> String {
        switch environment {
        case .production: return "production"
        case .sandbox: return "sandbox"
        case .xcode: return "xcode"
        default: return "unknown(\(environment.rawValue))"
        }
    }

    static func revocationReasonName(_ reason: Transaction.RevocationReason?) -> String {
        switch reason {
        case .none: return "none"
        case .developerIssue: return "developerIssue"
        case .other: return "other"
        default: return "unknown"
        }
    }

    static func offerTypeName(_ type: Transaction.OfferType?) -> String {
        switch type {
        case .none: return "none"
        case .introductory: return "introductory"
        case .promotional: return "promotional"
        case .code: return "code"
        default: return "unknown"
        }
    }

    static func stateName(_ state: Product.SubscriptionInfo.RenewalState) -> String {
        switch state {
        case .subscribed: return "subscribed"
        case .expired: return "expired"
        case .inGracePeriod: return "inGracePeriod"
        case .inBillingRetryPeriod: return "inBillingRetryPeriod"
        case .revoked: return "revoked"
        default: return "unknown(\(state.rawValue))"
        }
    }

    static func expirationReasonName(_ reason: Product.SubscriptionInfo.RenewalInfo.ExpirationReason?) -> String {
        switch reason {
        case .none: return "none"
        case .autoRenewDisabled: return "autoRenewDisabled"
        case .billingError: return "billingError"
        case .didNotConsentToPriceIncrease: return "didNotConsentToPriceIncrease"
        case .productUnavailable: return "productUnavailable"
        case .unknown: return "unknown"
        default: return "other"
        }
    }

    static func priceIncreaseName(_ status: Product.SubscriptionInfo.RenewalInfo.PriceIncreaseStatus?) -> String {
        switch status {
        case .none: return "none"
        case .noIncreasePending: return "noIncreasePending"
        case .pending: return "pending"
        case .agreed: return "agreed"
        }
    }

    static func dateText(_ date: Date?) -> String {
        guard let date else { return "none" }
        return date.formatted(.iso8601)
    }

    // MARK: - Metadata

    /// Everything the support needs to judge one transaction. `id` and `originalId` are
    /// pseudonymous and allow an App Store Server lookup.
    static func metadata(for transaction: Transaction, verified: Bool) -> Logger.Metadata {
        [
            "verified": "\(verified)",
            "productId": "\(transaction.productID)",
            "productType": "\(transaction.productType.rawValue)",
            "ownership": "\(ownershipName(transaction.ownershipType))",
            "environment": "\(environmentName(transaction.environment))",
            "purchaseDate": "\(dateText(transaction.purchaseDate))",
            "originalPurchaseDate": "\(dateText(transaction.originalPurchaseDate))",
            "expirationDate": "\(dateText(transaction.expirationDate))",
            "revocationDate": "\(dateText(transaction.revocationDate))",
            "revocationReason": "\(revocationReasonName(transaction.revocationReason))",
            "isUpgraded": "\(transaction.isUpgraded)",
            "subscriptionGroupId": "\(transaction.subscriptionGroupID ?? "none")",
            "offerType": "\(offerTypeName(transaction.offer?.type))",
            "transactionId": "\(transaction.id)",
            "originalId": "\(transaction.originalID)"
        ]
    }

    static func metadata(for status: Product.SubscriptionInfo.Status) -> Logger.Metadata {
        var metadata: Logger.Metadata = ["state": "\(stateName(status.state))"]
        switch status.transaction {
        case .verified(let transaction):
            metadata["productId"] = "\(transaction.productID)"
            metadata["ownership"] = "\(ownershipName(transaction.ownershipType))"
            metadata["expirationDate"] = "\(dateText(transaction.expirationDate))"
            metadata["transactionId"] = "\(transaction.id)"
            metadata["originalId"] = "\(transaction.originalID)"

        case .unverified(let transaction, _):
            metadata["productId"] = "\(transaction.productID)"
            metadata["transactionVerified"] = "false"
        }
        switch status.renewalInfo {
        case .verified(let info), .unverified(let info, _):
            metadata["willAutoRenew"] = "\(info.willAutoRenew)"
            metadata["autoRenewPreference"] = "\(info.autoRenewPreference ?? "none")"
            metadata["currentProductId"] = "\(info.currentProductID)"
            metadata["expirationReason"] = "\(expirationReasonName(info.expirationReason))"
            metadata["gracePeriodExpirationDate"] = "\(dateText(info.gracePeriodExpirationDate))"
            metadata["isInBillingRetry"] = "\(info.isInBillingRetry)"
            metadata["priceIncreaseStatus"] = "\(priceIncreaseName(info.priceIncreaseStatus))"
            metadata["renewalInfoVerified"] = "\(renewalIsVerified(status.renewalInfo))"
        }
        return metadata
    }

    private static func renewalIsVerified(_ result: VerificationResult<Product.SubscriptionInfo.RenewalInfo>) -> Bool {
        if case .verified = result { return true }
        return false
    }

    // MARK: - Log calls

    /// One line for a transaction that was not part of `currentEntitlements`' decision itself.
    static func logTransaction(_ message: Logger.Message, _ result: VerificationResult<Transaction>) {
        switch result {
        case .verified(let transaction):
            Logger.inAppPurchase.notice(message, metadata: metadata(for: transaction, verified: true))

        case .unverified(let transaction, let error):
            var metadata = metadata(for: transaction, verified: false)
            metadata["error"] = "\(LogRedact.describe(error))"
            Logger.inAppPurchase.error(message, metadata: metadata)
        }
    }

    /// Remembers whether the status was already logged in this process.
    private actor LaunchGate {
        private var claimed = false

        func claim() -> Bool {
            defer { claimed = true }
            return !claimed
        }
    }

    private static let subscriptionStatusGate = LaunchGate()

    /// ``logSubscriptionStatus()`` at most once per app launch, however often the premium status is read.
    static func logSubscriptionStatusOncePerLaunch() async {
        guard await subscriptionStatusGate.claim() else { return }
        await logSubscriptionStatus()
    }

    /// The renewal state of the app's subscription group: why a subscription is or is not running.
    static func logSubscriptionStatus() async {
        do {
            let statuses = try await Product.SubscriptionInfo.status(for: PremiumProduct.subscriptionGroupID)
            Logger.inAppPurchase.notice("Subscription statuses", metadata: ["count": "\(statuses.count)"])
            for status in statuses {
                Logger.inAppPurchase.notice("Subscription status", metadata: metadata(for: status))
            }
        } catch {
            Logger.inAppPurchase.error("Loading subscription status failed", metadata: [
                "error": "\(LogRedact.describe(error))"
            ])
        }
    }

    /// Storefront and payment capability, once at start.
    static func logEnvironment() async {
        let storefront = await Storefront.current
        Logger.inAppPurchase.notice("Store environment", metadata: [
            "storefrontCountry": "\(storefront?.countryCode ?? "none")",
            "canMakePayments": "\(AppStore.canMakePayments)"
        ])
    }
}
