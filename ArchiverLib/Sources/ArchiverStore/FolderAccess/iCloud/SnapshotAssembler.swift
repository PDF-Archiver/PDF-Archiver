//
//  SnapshotAssembler.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 29.09.26.
//

import ArchiverModels
import Foundation

/// Folds `NSMetadataQuery`'s events, in the order the query's queue posted them, into Folder Snapshots.
///
/// Nothing leaves before the Initial Snapshot: an update that arrives earlier describes only the
/// changed items, and a snapshot built from it would make every other document look deleted.
struct SnapshotAssembler {
    /// One notification of the query, already read on the query's queue: `NSMetadataItem` is not
    /// `Sendable` and must not travel to the consumer.
    enum Event: Sendable {
        case initialSnapshot([DocumentInformation])
        case update(added: [DocumentInformation], updated: [DocumentInformation], removed: [URL])

        /// The event's name in the log.
        var name: String {
            switch self {
            case .initialSnapshot: "initial"
            case .update: "update"
            }
        }
    }

    private var currentDocuments: [Int: DocumentInformation] = [:]
    /// Sorted, so it is compared without a second sort. `nil` until the Initial Snapshot went out.
    private var lastSent: [DocumentInformation]?

    /// Returns the Folder Snapshot to send for `event`, or `nil` when there is nothing new to send.
    ///
    /// Sorted by path. Builds no temporary copies of the whole archive: it runs on every batch of
    /// the query, and each copy of a large archive used to add to the memory peak.
    mutating func apply(_ event: Event) -> [DocumentInformation]? {
        switch event {
        case .initialSnapshot(let results):
            currentDocuments = [:]
            currentDocuments.reserveCapacity(results.count)
            // The last result of a duplicate id wins.
            for document in results {
                currentDocuments[document.id] = document
            }

        case let .update(added, updated, removed):
            for change in added {
                currentDocuments[change.id] = change
            }
            for change in updated {
                currentDocuments[change.id] = change
            }
            if !removed.isEmpty {
                let removed = Set(removed)
                let removedIDs = currentDocuments.compactMap { removed.contains($0.value.url) ? $0.key : nil }
                for id in removedIDs {
                    currentDocuments[id] = nil
                }
            }
            guard lastSent != nil else { return nil }
        }

        let documents = currentDocuments.values.sorted()
        guard lastSent != documents else { return nil }
        lastSent = documents
        return documents
    }
}
