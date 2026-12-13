import Foundation
import StoreKit
import Testing

@testable import ArchiverFeatures

struct IAPLogTests {
    @Test
    func ownershipNamesAreStable() {
        #expect(IAPLog.ownershipName(.purchased) == "purchased")
        #expect(IAPLog.ownershipName(.familyShared) == "familyShared")
    }

    @Test
    func environmentNamesAreStable() {
        #expect(IAPLog.environmentName(.production) == "production")
        #expect(IAPLog.environmentName(.sandbox) == "sandbox")
        #expect(IAPLog.environmentName(.xcode) == "xcode")
    }

    @Test
    func revocationReasonNamesAreStable() {
        #expect(IAPLog.revocationReasonName(nil) == "none")
        #expect(IAPLog.revocationReasonName(.developerIssue) == "developerIssue")
        #expect(IAPLog.revocationReasonName(.other) == "other")
    }

    @Test
    func offerTypeNamesAreStable() {
        #expect(IAPLog.offerTypeName(nil) == "none")
        #expect(IAPLog.offerTypeName(.introductory) == "introductory")
        #expect(IAPLog.offerTypeName(.promotional) == "promotional")
        #expect(IAPLog.offerTypeName(.code) == "code")
    }

    @Test
    func renewalStateNamesAreStable() {
        #expect(IAPLog.stateName(.subscribed) == "subscribed")
        #expect(IAPLog.stateName(.expired) == "expired")
        #expect(IAPLog.stateName(.inGracePeriod) == "inGracePeriod")
        #expect(IAPLog.stateName(.inBillingRetryPeriod) == "inBillingRetryPeriod")
        #expect(IAPLog.stateName(.revoked) == "revoked")
    }

    @Test
    func expirationReasonNamesAreStable() {
        #expect(IAPLog.expirationReasonName(nil) == "none")
        #expect(IAPLog.expirationReasonName(.autoRenewDisabled) == "autoRenewDisabled")
        #expect(IAPLog.expirationReasonName(.billingError) == "billingError")
    }

    @Test
    func datesAreLoggedAsISO8601OrNone() {
        #expect(IAPLog.dateText(nil) == "none")
        #expect(IAPLog.dateText(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00Z")
    }
}
