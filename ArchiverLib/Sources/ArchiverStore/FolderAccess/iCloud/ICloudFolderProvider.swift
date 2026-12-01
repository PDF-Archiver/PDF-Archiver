//
//  ICloudFolderProvider.swift
//  
//
//  Created by Julian Kahnert on 19.08.20.
//

import ArchiverModels
import Foundation
import Logging

final class ICloudFolderProvider: FolderProvider {

    private static let tempFolderName = "temp"

    let baseUrl: URL
    let currentDocumentsStream: AsyncStream<[DocumentInformation]>
    private let currentDocumentsStreamContinuation: AsyncStream<[DocumentInformation]>.Continuation

    private let metadataQuery: NSMetadataQuery

    private var snapshots = SnapshotAssembler()
    private var lastSentAt: ContinuousClock.Instant?
    private var observationTask: Task<Void, Never>?
    /// Delivers `NSMetadataQuery`'s notifications off the main thread: the observer below reads
    /// each `NSMetadataItem` synchronously (it is not `Sendable`), which includes the per-item
    /// resource read `uniqueId()` makes - main would otherwise stall on every batch of changes.
    nonisolated private static let metadataQueryOperationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    /// Boxed so its own `deinit` removes the observers: a non-`Sendable` array could not be read
    /// from `ICloudFolderProvider`'s `deinit` directly without an unsafe opt-out.
    private var notificationTokenBox: NotificationTokenBox?

    init(baseUrl: URL) throws {
        self.baseUrl = baseUrl

        // Snapshots are complete and idempotent, so only the newest one is worth keeping around
        // while a consumer is still catching up - buffering a backlog would only delay it further.
        let (stream, continuation) = AsyncStream.makeStream(of: [DocumentInformation].self, bufferingPolicy: .bufferingNewest(1))
        currentDocumentsStream = stream
        currentDocumentsStreamContinuation = continuation

        self.metadataQuery = NSMetadataQuery()

        // get all pdf documents
        let predicate = NSPredicate(format: "%K ENDSWITH[c] '.pdf'", NSMetadataItemFSNameKey)

        let notContainsTempPath = NSPredicate(format: "(NOT (%K CONTAINS[c] %@)) AND (NOT (%K CONTAINS[c] %@))", NSMetadataItemPathKey, "/\(Self.tempFolderName)/", NSMetadataItemPathKey, "/.Trash/")
        metadataQuery.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [predicate, notContainsTempPath] )

        // update the file status roughly once per second, while downloading
        metadataQuery.notificationBatchingInterval = 1.0

        /*
         Ask for both in-container documents and external documents so that
         the user gets to interact with all the documents she or he has ever
         opened in the application, without having to pull the document picker
         again and again.
         */
        metadataQuery.searchScopes = [
            NSMetadataQueryUbiquitousDocumentsScope
        ]

        // the operationQueue of the `NSMetadataQuery` must be serial - a dedicated background queue
        // keeps the per-item resource reads below off the main thread
        metadataQuery.operationQueue = Self.metadataQueryOperationQueue

        // Unbounded: an update is a delta, and dropping one would lose a document.
        let (events, eventsContinuation) = AsyncStream.makeStream(of: SnapshotAssembler.Event.self)
        let query = metadataQuery
        let center = NotificationCenter.default
        // Registered here, synchronously and before the query starts: `DidFinishGathering` is posted
        // exactly once, and a query that finished before an `await`ed loop began iterating would
        // post it into the void - this provider would then never yield a single snapshot.
        // Both observers run on the query's serial queue, the only place its results are read:
        // reading them anywhere else raced the query's own update and crashed in `resultAtIndex:`.
        notificationTokenBox = NotificationTokenBox([
            // Scoped to `metadataQuery`: macOS runs a second provider for the observed folder, and
            // an unscoped observer would merge that folder's items into this one's snapshot.
            center.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: metadataQuery, queue: nil) { _ in
                Self.log.debug("Documents query finished initial fetch.")
                eventsContinuation.yield(.initialSnapshot(Self.readResults(of: query)))
            },
            center.addObserver(forName: .NSMetadataQueryDidUpdate, object: metadataQuery, queue: nil) { notification in
                eventsContinuation.yield(Self.readUpdate(notification))
            }
        ])

        // `startQuery` must run on the query's `operationQueue` or on main (NSMetadata.h). `stop()`
        // goes through the same serial queue, so a provider stopped before this operation ran is
        // never started afterwards.
        Self.metadataQueryOperationQueue.addOperation {
            query.start()
            Self.log.debug("Starting the documents query.")
        }

        observationTask = Task(priority: .utility) { [weak self] in
            // A single consumer keeps the order the query's queue gave the events.
            for await event in events {
                guard let self else { return }
                apply(event)
            }
        }
    }

    deinit {
        Self.log.debug("deinit ICloudFolderProvider")
        observationTask?.cancel()
        Self.stopOnQueue(metadataQuery)
    }

    func stop() {
        observationTask?.cancel()
        observationTask = nil
        notificationTokenBox = nil
        Self.stopOnQueue(metadataQuery)
    }

    /// Queued behind the `start()` operation from `init`, so start and stop keep their order.
    nonisolated private static func stopOnQueue(_ query: NSMetadataQuery) {
        metadataQueryOperationQueue.addOperation {
            query.stop()
        }
    }

    /// Frees its `NotificationCenter` observers when it deallocates, so `ICloudFolderProvider`'s
    /// own `deinit` never has to touch the non-`Sendable` tokens directly.
    private final class NotificationTokenBox {
        private let tokens: [any NSObjectProtocol]

        init(_ tokens: [any NSObjectProtocol]) {
            self.tokens = tokens
        }

        deinit {
            tokens.forEach(NotificationCenter.default.removeObserver)
        }
    }

    /// Runs on the query's queue: `NSMetadataItem` is not `Sendable` and must not travel to the
    /// observation task.
    nonisolated private static func readUpdate(_ notification: Notification) -> SnapshotAssembler.Event {
        func items(_ key: String) -> [NSMetadataItem] {
            notification.userInfo?[key] as? [NSMetadataItem] ?? []
        }
        return .update(added: items(NSMetadataQueryUpdateAddedItemsKey).compactMap { $0.createDetails() },
                       updated: items(NSMetadataQueryUpdateChangedItemsKey).compactMap { $0.createDetails() },
                       // URL only: `createDetails()` reads the file's id, which fails once the file is gone
                       // and silently dropped every removal.
                       removed: items(NSMetadataQueryUpdateRemovedItemsKey).compactMap {
                           ($0.value(forAttribute: NSMetadataItemURLKey) as? URL)?.normalized()
                       })
    }

    /// Runs on the query's queue, the only place its result list is safe to read.
    nonisolated private static func readResults(of query: NSMetadataQuery) -> [DocumentInformation] {
        query.disableUpdates()
        defer { query.enableUpdates() }
        return (0..<query.resultCount).compactMap { index in
            guard let result = query.result(at: index) as? NSMetadataItem else {
                assertionFailure("Could not cast result \(index) to NSMetadataItem")
                return nil
            }
            return result.createDetails()
        }
    }

    private func apply(_ event: SnapshotAssembler.Event) {
        guard let documents = snapshots.apply(event) else { return }
        send(documents, source: event)
    }

    private func send(_ documents: [DocumentInformation], source: SnapshotAssembler.Event) {
        let now = ContinuousClock.now
        let gap = lastSentAt.map { "\($0.duration(to: now))" } ?? "first"
        log.debug("Sending documents snapshot", metadata: [
            "count": "\(documents.count)",
            "source": "\(source.name)",
            "gapSinceLastSnapshot": "\(gap)"
        ])
        lastSentAt = now

        currentDocumentsStreamContinuation.yield(documents)
    }

    // MARK: - API

    static func canHandle(_ url: URL) -> Bool {
        guard let cloudUrl = FileManager.default.iCloudDriveURL else {
            // this is a valid situation, if no iCloud Drive is available
            return false
        }
        return url.isUnder(cloudUrl)
    }

    func delete(url: URL) throws {
        // trash items (not remove) to let users restore them if needed
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}

extension NSMetadataItem: nonisolated Log {
    nonisolated func createDetails() -> DocumentInformation? {
        // get the document path
        guard let documentUrl = value(forAttribute: NSMetadataItemURLKey) as? URL else {
            log.errorAndAssert("Could not parse Metadata URL.")
            return nil
        }

        // get file size and filename
        guard let size = value(forAttribute: NSMetadataItemFSSizeKey) as? Int64 else {
            log.errorAndAssert("Could not parse Metadata Size.")
            return nil
        }

        // The file's own status, not the query's: on macOS the query called files remote that had
        // been on disk for weeks. Unlike size and dates, this resource value holds before a download.
        var statusUrl = documentUrl
        // The item may hand out the same `NSURL` every time, whose cache would keep an old status.
        statusUrl.removeAllCachedResourceValues()
        let statusValues: URLResourceValues
        do {
            statusValues = try statusUrl.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey])
        } catch {
            log.errorAndAssert("Could not read download status.", metadata: ["error": "\(LogRedact.describe(error))"])
            return nil
        }
        guard let downloadingStatus = statusValues.ubiquitousItemDownloadingStatus else {
            // The file left this URL after the query saw it, e.g. renamed or moved. Its next update reports it again.
            log.warning("Could not parse download status.")
            return nil
        }
        let percentDownloaded = (value(forAttribute: NSMetadataUbiquitousItemPercentDownloadedKey) as? NSNumber)?.doubleValue
        guard let documentStatus = downloadingStatus.documentStatus(isDownloading: statusValues.ubiquitousItemIsDownloading ?? false,
                                                                    percentDownloaded: percentDownloaded) else {
            // do not crash on future/unknown status values - just skip this item
            log.criticalAndAssert("Unkown download status.", metadata: ["status": "\(downloadingStatus.rawValue)"])
            return nil
        }

        // The metadata attributes answer before a download; the URL resource values of an
        // undownloaded item return stub data.
        let normalizedUrl = documentUrl.normalized()
        guard let id = normalizedUrl.uniqueId() else {
            // A file deleted or moved between the query and this read is no error.
            if !FileManager.default.fileExists(atPath: documentUrl.path) {
                log.info("Skipping a file that disappeared while reading its metadata.")
                return nil
            }
            log.errorAndAssert("Could not fetch unique id from url.")
            return nil
        }

        // `isTagged` is unknown here - only `ArchiveStore` knows `untaggedFolders`, and adjusts it
        // before the item reaches the indexer.
        return DocumentInformation(id: id,
                                   url: normalizedUrl,
                                   isTagged: false,
                                   sizeInBytes: Double(size),
                                   downloadStatus: documentStatus,
                                   creationDate: value(forAttribute: NSMetadataItemFSCreationDateKey) as? Date,
                                   contentModificationDate: value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date)
    }
}

extension URLUbiquitousItemDownloadingStatus {
    /// The read model's `downloadStatus`: 1 on this device, 0 remote, the progress while downloading.
    /// `nil` for a status this SDK does not know yet.
    func documentStatus(isDownloading: Bool, percentDownloaded: Double?) -> Double? {
        switch self {
        case .current, .downloaded:
            return 1

        case .notDownloaded:
            guard isDownloading else { return 0 }
            return max((percentDownloaded ?? 0) / 100, 0)

        default:
            return nil
        }
    }
}

// Unchecked: Foundation does not mark `NSMetadataQuery` `Sendable`. The provider only shares the query
// with its observers and the operations on its serial `operationQueue`: results are read, and the
// query started and stopped, solely on that queue. Remove once Foundation
// declares the conformance itself.
extension NSMetadataQuery: @unchecked @retroactive Sendable {}
