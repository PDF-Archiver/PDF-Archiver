//
//  LocalFileProvider.swift
//  
//
//  Created by Julian Kahnert on 17.08.20.
//

import ArchiverModels
import AsyncAlgorithms
import Foundation
import Logging

final class LocalFolderProvider: FolderProvider {

    let baseUrl: URL
    let currentDocumentsStream: AsyncStream<[DocumentInformation]>
    private let currentDocumentsStreamContinuation: AsyncStream<[DocumentInformation]>.Continuation

    private let didAccessSecurityScope: Bool

    private let watcher: DirectoryDeepWatcher
    private let fileManager = FileManager.default
    private let fileProperties: [URLResourceKey] = [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey, .fileSizeKey, .localizedNameKey, .creationDateKey, .contentModificationDateKey]
    private var observationTask: Task<Void, Never>?

    required init(baseUrl: URL) throws {
        self.baseUrl = baseUrl

        let (stream, continuation) = AsyncStream.makeStream(of: [DocumentInformation].self)
        currentDocumentsStream = stream
        currentDocumentsStreamContinuation = continuation

        self.didAccessSecurityScope = baseUrl.startAccessingSecurityScopedResource()

        Self.log.debug("Creating file provider.", metadata: ["url": "\(LogRedact.shape(baseUrl))"])

        self.watcher = try DirectoryDeepWatcher(at: baseUrl)

        observationTask = Task(priority: .background) { [weak self] in
            guard let self else { return }

            // build initial changes
            let documents = await Self.createDocuments(at: baseUrl, with: fileProperties)
            currentDocumentsStreamContinuation.yield(documents)

            // listen to changes in folder
            // we debounce this because the `DirectoryDeepWatcher` currently triggers too often
            for await _ in watcher.changedUrlStream.debounce(for: .milliseconds(500)) {
                let documents = await Self.createDocuments(at: baseUrl, with: fileProperties)
                currentDocumentsStreamContinuation.yield(documents)
            }
        }
    }

    deinit {
        observationTask?.cancel()
        guard didAccessSecurityScope else { return }
        baseUrl.stopAccessingSecurityScopedResource()
    }

    func stop() {
        observationTask?.cancel()
        observationTask = nil
    }

    // MARK: - API

    static func canHandle(_ url: URL) -> Bool {
        // we must add the security scope here, because the LocalFolderProvider is not initialized when this functions gets called
        url.securityScope {
            FileManager.default.isReadableFile(atPath: $0.path) &&
                FileManager.default.isWritableFile(atPath: $0.path)
        }
    }

    func delete(url: URL) throws {
        #if os(macOS)
        try fileManager.trashItem(at: url, resultingItemURL: nil)
        #else
        // trash is not possible for local documents on iOS
        // => document appears again after relaunch
        // => we have to use removeItem on iOS
        try fileManager.removeItem(at: url)
        #endif
    }

    // MARK: - Helper Functions

    /// Off `FolderProviderActor`: the walk reads every file's resource values, and every other
    /// provider's save, rename and stop would queue behind it for the whole archive.
    @concurrent
    nonisolated private static func createDocuments(at baseUrl: URL, with fileProperties: [URLResourceKey]) async -> [DocumentInformation] {
        return FileManager.default.getFilesRecursive(at: baseUrl, with: fileProperties)
            .filter { $0.pathExtension.lowercased() == "pdf" }
            .compactMap { url -> DocumentInformation? in

                // we do not want to track trashed files
                guard !url.pathComponents.contains(".Trash") else { return nil }

                guard let resourceValues = try? url.resourceValues(forKeys: Set(fileProperties)),
                      let fileSize = resourceValues.fileSize else {
                    log.errorAndAssert("Could not fetch resource values from url.", metadata: ["url": "\(LogRedact.shape(url))"])
                    return nil
                }
                let normalizedUrl = url.normalized()
                guard let id = normalizedUrl.uniqueId() else {
                    // A file deleted or moved between the walk and this read is no error.
                    if !FileManager.default.fileExists(atPath: url.path) {
                        log.info("Skipping a file that disappeared while scanning.", metadata: ["url": "\(LogRedact.shape(url))"])
                        return nil
                    }
                    log.errorAndAssert("Could not fetch unique id from url.", metadata: ["url": "\(LogRedact.shape(url))"])
                    return nil
                }

                let downloadStatus = getDownloadStatus(from: resourceValues)
                // `isTagged` is unknown here - only `ArchiveStore` knows `untaggedFolders`, and
                // adjusts it before the item reaches the indexer.
                return DocumentInformation(id: id,
                                           url: normalizedUrl,
                                           isTagged: false,
                                           sizeInBytes: Double(fileSize),
                                           downloadStatus: downloadStatus,
                                           creationDate: resourceValues.creationDate,
                                           contentModificationDate: resourceValues.contentModificationDate)
            }
            .sorted { $0.url.path < $1.url.path }
    }

    nonisolated private static func getDownloadStatus(from values: URLResourceValues) -> Double {
        let downloadStatus: Double
        if values.ubiquitousItemIsDownloading ?? false {
            downloadStatus = 0.123
        } else if values.ubiquitousItemDownloadingStatus == URLUbiquitousItemDownloadingStatus.notDownloaded {
            // remote
            downloadStatus = 0
        } else {
            // local
            downloadStatus = 1
        }
        return downloadStatus
    }
}
