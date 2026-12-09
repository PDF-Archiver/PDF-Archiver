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
import CryptoKit
import Foundation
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
    /// Without a previous state (the first sync of a launch) the whole index is rebuilt - unless the
    /// client state the system stored with the index already matches the documents.
    var rebuilds: Bool
    var removedIDs: [String]
    var changedDocuments: [Document]
    var fingerprints: [String: String]

    static func make(previous: [String: String]?, documents: [Document]) -> SpotlightIndexPlan {
        let fingerprints = Dictionary(documents.map { ("\($0.id)", fingerprint(of: $0)) }, uniquingKeysWith: { _, last in last })
        guard let previous else {
            return SpotlightIndexPlan(rebuilds: true, removedIDs: [], changedDocuments: documents, fingerprints: fingerprints)
        }
        return SpotlightIndexPlan(
            rebuilds: false,
            removedIDs: previous.keys.filter { fingerprints[$0] == nil }.sorted(),
            changedDocuments: documents.filter { previous["\($0.id)"] != fingerprints["\($0.id)"] },
            fingerprints: fingerprints
        )
    }

    /// What Core Spotlight stores with the index: equal fingerprints mean an equal index.
    var clientState: Data {
        let text = fingerprints.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        return Data(SHA256.hash(data: Data(text.utf8)))
    }

    private static func fingerprint(of document: Document) -> String {
        [document.url.lastPathComponent, document.specification, document.tags.sorted().joined(separator: ","), "\(document.date.timeIntervalSince1970)"]
            .joined(separator: "|")
    }

    /// The documents the Shortcuts picker suggests; a change of this set means new app shortcut parameters.
    static func suggestedIDs(of documents: [Document]) -> [Int] {
        documents.sorted { $0.date > $1.date }.prefix(20).map(\.id)
    }
}

private actor SpotlightIndexState {
    private var fingerprints: [String: String]?
    private var suggestedIDs: [Int]?
    private var isRunning = false

    /// Single-flight: a second `keepIndexInSync` would race the first one's batches.
    func start() -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        return true
    }

    func stop() {
        isRunning = false
    }

    func plan(for documents: [Document]) -> SpotlightIndexPlan {
        SpotlightIndexPlan.make(previous: fingerprints, documents: documents)
    }

    func commit(_ plan: SpotlightIndexPlan) {
        fingerprints = plan.fingerprints
    }

    func reset() {
        fingerprints = nil
    }

    /// `true` if the suggested set differs from the one last reported (or none was reported yet).
    func suggestedSetChanged(to ids: [Int]) -> Bool {
        defer { suggestedIDs = ids }
        return suggestedIDs != ids
    }
}

/// The completion-handler API wrapped in throwing continuations: the async overloads do not report
/// the index's errors, and a failed update must not be committed.
private struct SpotlightIndex: @unchecked Sendable {
    let index = CSSearchableIndex.default()

    func lastClientState() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            index.fetchLastClientState { data, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: data) }
            }
        }
    }

    func beginBatch() {
        index.beginBatch()
    }

    func endBatch(clientState: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            index.endBatch(withClientState: clientState) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func deleteAll() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            index.deleteAllSearchableItems { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func delete(identifiers: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            index.deleteSearchableItems(withIdentifiers: identifiers) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func index(_ items: [CSSearchableItem]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            index.indexSearchableItems(items) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}

extension SpotlightStoreDependency: DependencyKey {
    static let liveValue: SpotlightStoreDependency = {
        let state = SpotlightIndexState()
        let spotlight = SpotlightIndex()

        @Sendable func apply(_ documents: [Document]) async {
            let plan = await state.plan(for: documents)
            do {
                // The documents' IDs are stable across launches, so an index whose stored client
                // state matches needs no work at all.
                if plan.rebuilds, try await spotlight.lastClientState() == plan.clientState {
                    await state.commit(plan)
                    return
                }
                spotlight.beginBatch()
                do {
                    if plan.rebuilds {
                        try await spotlight.deleteAll()
                    } else if !plan.removedIDs.isEmpty {
                        try await spotlight.delete(identifiers: plan.removedIDs)
                    }
                    if !plan.changedDocuments.isEmpty {
                        let items = plan.changedDocuments.map {
                            CSSearchableItem(uniqueIdentifier: "\($0.id)", domainIdentifier: nil, attributeSet: $0.searchableAttributes)
                        }
                        try await spotlight.index(items)
                    }
                } catch {
                    // An empty client state never matches, so the next launch rebuilds.
                    try? await spotlight.endBatch(clientState: Data())
                    throw error
                }
                try await spotlight.endBatch(clientState: plan.clientState)
                await state.commit(plan)
                Logger.app.debug("Spotlight index updated", metadata: [
                    "indexed": "\(plan.changedDocuments.count)",
                    "removed": "\(plan.removedIDs.count)"
                ])
            } catch {
                // The next change starts over with a full rebuild.
                await state.reset()
                Logger.app.error("Failed to update Spotlight index", metadata: ["error": "\(LogRedact.describe(error))"])
            }
        }

        return SpotlightStoreDependency(
            keepIndexInSync: {
                @Dependency(\.continuousClock) var clock
                guard await state.start() else { return }
                do {
                    for try await documents in DocumentLookup.taggedDocumentChanges() {
                        await apply(documents)
                        if await state.suggestedSetChanged(to: SpotlightIndexPlan.suggestedIDs(of: documents)) {
                            await MainActor.run {
                                NotificationCenter.default.post(name: .suggestedDocumentsDidChange, object: nil)
                            }
                        }
                        // One sync is enough for the many transactions of a busy reconcile.
                        try await clock.sleep(for: .seconds(2))
                    }
                } catch is CancellationError {
                    // The app is closing.
                } catch {
                    Logger.app.error("Spotlight observation ended", metadata: ["error": "\(LogRedact.describe(error))"])
                }
                await state.stop()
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
