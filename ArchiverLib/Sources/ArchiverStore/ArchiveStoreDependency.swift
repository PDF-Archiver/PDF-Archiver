//
//  ArchiveStoreDependency.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 07.07.25.
//

import ArchiverModels
import ComposableArchitecture
import Foundation
import Logging

@DependencyClient
public struct ArchiveStoreDependency: Sendable {
    public var reloadDocuments: @Sendable () async throws -> Void
    public var startDownloadOf: @Sendable (URL) async throws -> Void
    public var evictDocumentAt: @Sendable (URL) async throws -> Void
    public var deleteDocumentAt: @Sendable (URL) async throws -> Void
    public var parseFilename: @Sendable (String) async -> (date: Date?, specification: String?, tagNames: [String]?) = { _ in (nil, nil, nil) }
    public var saveDocument: @Sendable (Document, Bool) async throws -> Void
    public var setArchiveStorageType: @Sendable (StorageType) async throws -> Void
}

extension ArchiveStoreDependency: TestDependencyKey {
    public static let previewValue = Self(
        reloadDocuments: { },
        startDownloadOf: { _ in },
        evictDocumentAt: { _ in },
        deleteDocumentAt: { _ in },
        parseFilename: { _ in (nil, nil, nil) },
        saveDocument: { _, _ in },
        setArchiveStorageType: { _ in }
    )

    public static let testValue = Self()
}

extension ArchiveStoreDependency: DependencyKey {
    public static let liveValue = ArchiveStoreDependency(
        reloadDocuments: {
            return try await ArchiveStore.shared.reloadArchiveDocuments()
        },
        // Bypasses `ArchiveStore`/`FolderProviderActor` on purpose: `startDownloadingUbiquitousItem`
        // is itself thread-safe, and every caller only ever passes a document whose `downloadStatus`
        // is already known to be below 1, i.e. an iCloud item - the provider lookup this used to
        // queue behind would only have picked the same iCloud provider back out again.
        startDownloadOf: { url in
            Logger.archiveStore.notice("Requesting iCloud download", metadata: ["document": "\(LogRedact.token(url))"])
            try await onICloudQueue {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
        },
        // Bypasses ArchiveStore/FolderProviderActor on purpose, mirroring `startDownloadOf`.
        evictDocumentAt: { url in
            try await onICloudQueue {
                // Asks the file, not the storage type: a stored `nil` means the default iCloud archive,
                // and a custom folder may lie inside iCloud Drive.
                guard try url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem == true else { return }
                Logger.archiveStore.notice("Evicting local copy", metadata: ["document": "\(LogRedact.token(url))"])
                try FileManager.default.evictUbiquitousItem(at: url)
            }
        },
        deleteDocumentAt: { url in
            try await ArchiveStore.shared.delete(url: url)
        },
        parseFilename: { filename in
            await Document.parseFilename(filename)
        },
        saveDocument: { document, shouldUpdatePdfMetadata in
            try await ArchiveStore.shared.save(document, shouldUpdatePdfMetadata: shouldUpdatePdfMetadata)
        },
        setArchiveStorageType: { type in
            try await ArchiveStore.shared.update(with: type)
        }
    )
}

// `startDownloadingUbiquitousItem` and `evictUbiquitousItem` wait on the iCloud daemon, at times
// for minutes. On the cooperative pool the inbox prefetch blocked every thread with it.
private let iCloudDownloadQueue: DispatchQueue = {
    let queue = DispatchQueue(label: "de.JulianKahnert.PDFArchiver.icloud-download", qos: .utility)
    queue.setSpecific(key: iCloudQueueKey, value: ())
    return queue
}()

private let iCloudQueueKey = DispatchSpecificKey<Void>()

/// Runs a blocking iCloud daemon call on `iCloudDownloadQueue`, off the cooperative pool.
func onICloudQueue<Result: Sendable>(_ work: @escaping @Sendable () throws -> Result) async throws -> Result {
    try await withCheckedThrowingContinuation { continuation in
        iCloudDownloadQueue.async {
            continuation.resume(with: Swift.Result { try work() })
        }
    }
}

var isOnICloudQueue: Bool {
    DispatchQueue.getSpecific(key: iCloudQueueKey) != nil
}

public extension DependencyValues {
    var archiveStore: ArchiveStoreDependency {
        get { self[ArchiveStoreDependency.self] }
        set { self[ArchiveStoreDependency.self] = newValue }
    }
}
