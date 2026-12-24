import ArchiverModels
import Testing

@testable import ArchiverFeatures

struct FreeTierTests {
    @Test
    func threeDocumentsAreFree() {
        #expect(FreeTier.documentLimit == 3)
    }

    @Test(arguments: [(0, 3), (2, 1), (3, 0), (4, 0)])
    func theRemainingDocumentsNeverGoBelowZero(filed: Int, remaining: Int) {
        #expect(FreeTier.remainingDocuments(filed: filed) == remaining)
    }

    @Test(arguments: [(2, false), (3, true), (4, true)])
    func aUserWithoutPremiumReachesTheLimitWithTheThirdDocument(filed: Int, isReached: Bool) {
        #expect(FreeTier.isLimitReached(premiumStatus: .inactive, filed: filed) == isReached)
    }

    @Test(arguments: [PremiumStatus.loading, .active])
    func nothingIsLockedWithPremiumOrWhileTheStatusLoads(premiumStatus: PremiumStatus) {
        #expect(!FreeTier.isLimitReached(premiumStatus: premiumStatus, filed: FreeTier.documentLimit))
        #expect(!FreeTier.isLimitReached(premiumStatus: premiumStatus, filed: FreeTier.documentLimit + 1))
    }
}
