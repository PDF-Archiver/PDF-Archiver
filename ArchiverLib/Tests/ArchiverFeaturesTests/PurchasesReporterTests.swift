import Testing

@testable import ArchiverFeatures

struct PurchasesReporterTests {
    @Test
    func emptySnapshotSaysNone() {
        let text = PurchasesReporter.makeText(from: .init(storefrontCountry: nil,
                                                          entitlements: [],
                                                          premiumStatus: "inactive",
                                                          grantedBy: nil,
                                                          subscriptionStatuses: [],
                                                          subscriptionStatusError: nil))

        #expect(text == """
        Storefront country: none
        Premium status: inactive
        Granted by: none

        Current entitlements (0)
        none

        Subscription statuses (0)
        none
        """)
    }

    @Test
    func entitlementsAndStatusesAreListedWithSortedKeys() {
        let text = PurchasesReporter.makeText(from: .init(storefrontCountry: "DEU",
                                                          entitlements: [["productId": "LIFETIME", "grantsPremium": "true"]],
                                                          premiumStatus: "active",
                                                          grantedBy: "LIFETIME",
                                                          subscriptionStatuses: [["state": "expired", "productId": "A"]],
                                                          subscriptionStatusError: nil))

        #expect(text.contains("Storefront country: DEU"))
        #expect(text.contains("Granted by: LIFETIME"))
        #expect(text.contains("#1 grantsPremium=true productId=LIFETIME"))
        #expect(text.contains("#1 productId=A state=expired"))
    }

    @Test
    func statusErrorReplacesTheStatusList() {
        let text = PurchasesReporter.makeText(from: .init(storefrontCountry: "DEU",
                                                          entitlements: [],
                                                          premiumStatus: "inactive",
                                                          grantedBy: nil,
                                                          subscriptionStatuses: [],
                                                          subscriptionStatusError: "offline"))

        #expect(text.contains("Loading failed: offline"))
    }

    @Test
    func fieldsAreFlattenedFromMetadata() {
        #expect(PurchasesReporter.fields(from: ["a": "1", "b": "\(2)"]) == ["a": "1", "b": "2"])
    }
}
