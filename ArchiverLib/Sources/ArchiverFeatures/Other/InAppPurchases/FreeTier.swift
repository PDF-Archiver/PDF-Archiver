//
//  FreeTier.swift
//  ArchiverLib
//

import ArchiverModels

/// The free allowance: how many Inbox documents a user without premium may file.
enum FreeTier {
    static let documentLimit = 3

    static func remainingDocuments(filed: Int) -> Int {
        max(0, documentLimit - filed)
    }

    /// Only a known non-premium user can be at the limit: nothing is locked while the status loads.
    static func isLimitReached(premiumStatus: PremiumStatus, filed: Int) -> Bool {
        premiumStatus == .inactive && remainingDocuments(filed: filed) == 0
    }
}
