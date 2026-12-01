//
//  SpotlightStoreDependency.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 19.03.26.
//

import ArchiverDatabase
import ArchiverModels
import ComposableArchitecture
import CoreSpotlight
import Logging
import Shared

/// Keeps the system's Spotlight index in line with the tagged documents of the read model.
///
/// Data safety: this only ever talks to `CSSearchableIndex`. It reads rows from the database and
/// never opens, moves, renames or deletes a file.
@DependencyClient
struct SpotlightStoreDependency {
    /// Runs until cancelled and re-indexes whenever the tagged documents change.
    var keepIndexInSync: @Sendable () async -> Void
}

extension SpotlightStoreDependency: TestDependencyKey {
    static let previewValue = Self(keepIndexInSync: { })
    static let testValue = Self()
}

/// What one sync has to do, derived from the previous state, so it is testable without CoreSpotlight.
struct SpotlightIndexPlan: Equatable {
    /// The first sync of a launch starts from an empty index: entries of earlier launches may be
    /// stale, and a rebuilt database may have given other documents the same IDs.
    var deletesAll: Bool
    var removedIDs: [String]
    var changedDocuments: [Document]
    var fingerprints: [String: String]

    static func make(previous: [String: String]?, documents: [Document]) -> SpotlightIndexPlan {
        let fingerprints = Dictionary(documents.map { ("\($0.id)", fingerprint(of: $0)) }, uniquingKeysWith: { _, last in last })
        guard let previous else {
            return SpotlightIndexPlan(deletesAll: true, removedIDs: [], changedDocuments: documents, fingerprints: fingerprints)
        }
        return SpotlightIndexPlan(
            deletesAll: false,
            removedIDs: previous.keys.filter { fingerprints[$0] == nil }.sorted(),
            changedDocuments: documents.filter { previous["\($0.id)"] != fingerprints["\($0.id)"] },
            fingerprints: fingerprints
        )
    }

    private static func fingerprint(of document: Document) -> String {
        [document.url.lastPathComponent, document.specification, document.tags.sorted().joined(separator: ","), "\(document.date.timeIntervalSince1970)"]
            .joined(separator: "|")
    }
}

private actor SpotlightIndexState {
    private var fingerprints: [String: String]?

    func plan(for documents: [Document]) -> SpotlightIndexPlan {
        SpotlightIndexPlan.make(previous: fingerprints, documents: documents)
    }

    func commit(_ plan: SpotlightIndexPlan) {
        fingerprints = plan.fingerprints
    }

    func reset() {
        fingerprints = nil
    }
}

extension SpotlightStoreDependency: DependencyKey {
    static let liveValue: SpotlightStoreDependency = {
        let state = SpotlightIndexState()
        @Sendable func apply(_ documents: [Document]) async {
            let plan = await state.plan(for: documents)
            let index = CSSearchableIndex.default()
            do {
                if plan.deletesAll {
                    try await index.deleteAllSearchableItems()
                } else if !plan.removedIDs.isEmpty {
                    try await index.deleteSearchableItems(withIdentifiers: plan.removedIDs)
                }
                if !plan.changedDocuments.isEmpty {
                    let items = plan.changedDocuments.map {
                        CSSearchableItem(uniqueIdentifier: "\($0.id)", domainIdentifier: nil, attributeSet: $0.searchableAttributes)
                    }
                    try await index.indexSearchableItems(items)
                }
                await state.commit(plan)
                Logger.app.debug("Spotlight index updated", metadata: [
                    "indexed": "\(plan.changedDocuments.count)",
                    "removed": "\(plan.removedIDs.count)"
                ])
            } catch {
                // The next change starts over from an empty index.
                await state.reset()
                Logger.app.error("Failed to update Spotlight index", metadata: ["error": "\(error)"])
            }
        }

        return SpotlightStoreDependency(
            keepIndexInSync: {
                do {
                    for try await documents in DocumentLookup.taggedDocumentChanges() {
                        await apply(documents)
                        try await Task.sleep(for: .seconds(2))
                    }
                } catch is CancellationError {
                    return
                } catch {
                    Logger.app.error("Spotlight observation ended", metadata: ["error": "\(error)"])
                }
            }
        )
    }()
}

extension DependencyValues {
    var spotlightStore: SpotlightStoreDependency {
        get { self[SpotlightStoreDependency.self] }
        set { self[SpotlightStoreDependency.self] = newValue }
    }
}
