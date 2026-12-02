//
//  ArchiveStore.swift
//
//
//  Created by Julian Kahnert on 14.03.24.
//

import ArchiverDatabase
import ArchiverModels
import Dependencies
import Foundation
import Logging
import PDFKit.PDFDocument
import Shared
import Sharing
#if os(iOS)
import UIKit
#endif

public actor ArchiveStore: Log {
    public static let shared: ArchiveStore = {
        let store = ArchiveStore()
        Task(priority: .medium) {
            do {
                try await store.reloadArchiveDocuments()
            } catch {
                Logger.archiveStore.error("Failed to reload archive documents", metadata: ["error": "\(LogRedact.describe(error))"])
            }
        }
        return store
    }()

    @Dependency(\.archiveIndexer) private var archiveIndexer

    #if os(macOS)
    @Shared(.observedFolder) var observedFolderURL: URL?
    #endif

    private static let availableProvider: [any FolderProvider.Type] = [ICloudFolderProvider.self, LocalFolderProvider.self]

    private(set) var archiveFolder: URL!
    /// The running storage switch: save, delete and the import destination wait for it, so nothing writes into the old folders.
    private var switchTask: Task<Void, any Swift.Error>?
    /// Lets the switch's own final reload install the new providers while `switchTask` is still set.
    private var switchMayInstall = false
    private let pathManager: PathManager
    /// Old document path to new URL after the last switch: a save that waited for it still holds the old URL.
    private var movedDocuments: [String: URL] = [:]
    private var untaggedFolders: [URL] = []
    private var providers: [any FolderProvider] = []
    private var folderObservationTasks: [Task<Void, Never>] = []
    /// Counts `update()` calls: the actor suspends while it creates providers, so a second call
    /// interleaves with the first, and the superseded run must install nothing.
    private var updateCount = 0

    init(pathManager: PathManager = .shared) {
        self.pathManager = pathManager
        Logger.archiveStore.trace("[ArchiveStore] init called")
    }

    public func update(with type: StorageType) async throws {
        guard switchTask == nil else { throw StorageSwitchError.switchInProgress }
        let task = Task { try await self.performSwitch(to: type) }
        switchTask = task
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    var isSwitchingStorage: Bool { switchTask != nil }

    /// Waiting callers resume after the switch has set the new `archiveFolder`, so they target the new location.
    private func waitForSwitch() async {
        while let task = switchTask {
            _ = await task.result
        }
    }

    private func performSwitch(to type: StorageType) async throws {
        // `switchTask` is reset only after the reload has set the new archive folder.
        defer {
            switchMayInstall = false
            switchTask = nil
        }
        updateCount += 1

        // Nothing may watch the old folders while documents are copied.
        for provider in providers {
            await provider.stop()
        }
        providers = []
        folderObservationTasks.forEach { $0.cancel() }
        folderObservationTasks = []

        // Cancelling (also when iOS ends the background time) rolls the copy phase back.
        let manager = pathManager
        movedDocuments = [:]
        let work = Task { try await manager.setArchiveUrl(with: type) }
        #if os(iOS)
        let backgroundTask = await MainActor.run {
            let box = BackgroundTaskBox()
            box.identifier = UIApplication.shared.beginBackgroundTask(withName: "StorageSwitch") {
                work.cancel()
                box.end()
            }
            return box
        }
        #endif
        let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
        #if os(iOS)
        await backgroundTask.end()
        #endif

        switchMayInstall = true
        // On failure the old location stays active: watch it again.
        switch result {
        case .success(let moved):
            movedDocuments = moved
            try await reloadArchive()

        case .failure(let error):
            try? await reloadArchive()
            throw error
        }
    }

    private func currentURL(of url: URL) -> URL {
        movedDocuments[StorageMigration.key(url)] ?? url
    }

    func setSwitchTaskForTesting(_ task: Task<Void, any Swift.Error>?) {
        switchTask = task
    }

    private func reloadArchive() async throws {
        folderObservationTasks.forEach { $0.cancel() }
        folderObservationTasks.removeAll()

        let archiveUrl = try await pathManager.getArchiveUrl()
        let untaggedUrl = try await pathManager.getUntaggedUrl()
        await reload(archiveFolder: archiveUrl, untaggedFolder: untaggedUrl)
    }

    public func getUntaggedUrl() async throws -> URL {
        await waitForSwitch()
        return try await pathManager.getUntaggedUrl()
    }

    func update(archiveFolder: URL, untaggedFolders: [URL]) async {
        guard switchTask == nil || switchMayInstall else { return }
        updateCount += 1
        let updateID = updateCount

        // stop all current file providers to prevent watching changes while moving folders
        for provider in providers {
            await provider.stop()
        }
        // A newer `update()` ran while this one stopped the providers: clearing now would drop its
        // live providers and tasks unstopped, and leave this run's stale folders behind.
        guard updateID == updateCount else { return }
        providers = []
        folderObservationTasks.forEach { $0.cancel() }
        folderObservationTasks = []

        self.archiveFolder = archiveFolder
        self.untaggedFolders = untaggedFolders
        let observedFolders = [[archiveFolder], untaggedFolders]
            .flatMap(\.self)
            .getUniqueParents()
        var foundProviders: [(any FolderProvider)?] = []
        for observedFolder in observedFolders {
            let provider = await initProvider(for: observedFolder)
            foundProviders.append(provider)
        }
        let newProviders = foundProviders.compactMap(\.self)

        // Resolved before the roots are announced: nothing may suspend between the generation the
        // indexer hands out and the tasks that carry it, or those tasks are born superseded.
        var observed: [(provider: any FolderProvider, rootKey: String)] = []
        for provider in newProviders {
            let rootKey = await RootKey.of(provider.baseUrl)
            observed.append((provider, rootKey))
        }

        // A newer `update()` overtook this one. Announcing these roots now would supersede *its*
        // generation, and the indexer would drop every snapshot its live tasks deliver - the
        // progress indicator then spins for the rest of the process.
        guard updateID == updateCount else {
            await Self.stop(observed.map(\.provider))
            return
        }
        let generation = await archiveIndexer.setObservedRoots(observed.map(\.rootKey))
        guard updateID == updateCount else {
            await Self.stop(observed.map(\.provider))
            return
        }

        providers = newProviders
        folderObservationTasks = observed.map { provider, rootKey in
            Task {
                let folderChangeStream = await provider.currentDocumentsStream
                let rootURL = await provider.baseUrl
                for await changes in folderChangeStream {
                    guard !Task.isCancelled else { break }
                    Self.log.debug("Found documents", metadata: ["count": "\(changes.count)"])

                    // Only `ArchiveStore` knows `untaggedFolders`, so it stamps `isTagged` per item.
                    let items = changes.map { change -> DocumentInformation in
                        var item = change
                        item.isTagged = isTagged(change.url)
                        return item
                    }
                    await archiveIndexer.reconcile(items, rootKey, rootURL, generation)
                }
            }
        }
    }

    private static func stop(_ providers: [any FolderProvider]) async {
        for provider in providers {
            await provider.stop()
        }
    }

    @FolderProviderActor
    private func initProvider(for folder: URL) -> FolderProvider? {
        guard let provider = Self.availableProvider.first(where: { $0.canHandle(folder) }) else {
            Logger.archiveStore.errorAndAssert("Could not find a FolderProvider", metadata: ["folder": "\(LogRedact.shape(folder))"])
            NotificationCenter.default.createAndPost(title: "Folder Provider Error", message: "Could not find a folder provider for path:\n\(folder.absoluteString)", primaryButtonTitle: "OK")
            return nil
        }
        Logger.archiveStore.debug("Initialize new provider", metadata: ["folder": "\(LogRedact.shape(folder))"])
        do {
            return try provider.init(baseUrl: folder)
        } catch {
            Logger.archiveStore.error("Failed to create FolderProvider", metadata: ["error": "\(LogRedact.describe(error))"])
            NotificationCenter.default.postAlert(error)
            return nil
        }
    }

    private func getProvider(for url: URL) async throws -> any FolderProvider {
        for provider in providers {
            let baseUrl = await provider.baseUrl
            guard url.isUnder(baseUrl) else { continue }
            return provider
        }

        Logger.archiveStore.error("No provider found", metadata: ["url": "\(LogRedact.shape(url))"])
        let baseUrls = await self.providers.asyncMap { await $0.baseUrl }
        Logger.archiveStore.error("Providers", metadata: ["count": "\(baseUrls.count)"])
        throw ArchiveStore.Error.providerNotFound
    }

    public func save(_ document: Document, shouldUpdatePdfMetadata: Bool) async throws {
        await waitForSwitch()
        let url = currentURL(of: document.url)
        let filename = Document.createFilename(date: document.date, specification: document.specification, tags: document.tags)

        let foldername = String(filename.prefix(4))

        guard let archiveFolder = self.archiveFolder else {
            throw ArchiveStore.Error.providerNotFound
        }
        let documentProvider = try await getProvider(for: url)
        let archiveProvider = try await getProvider(for: archiveFolder)

        let isCrossProviderMove = await archiveProvider.baseUrl != documentProvider.baseUrl
        let writesMetadata = shouldUpdatePdfMetadata && !document.tags.isEmpty
        if isCrossProviderMove {
            // Copy, then delete the source: a conflict version would be dropped with it.
            try DocumentSafety.ensureRewritable(url)
        } else {
            if writesMetadata {
                try DocumentSafety.ensureRewritable(url)
            } else {
                try DocumentSafety.ensureAvailable(url, for: .moveOrDelete)
            }
        }

        // Never replace another document: a taken name gets a numeric suffix instead.
        let wantedFilepath = archiveFolder
            .appendingPathComponent(foldername)
            .appendingPathComponent(filename)
        let newFilepath = wantedFilepath.resolvingSymlinksInPath() == url.resolvingSymlinksInPath()
            ? wantedFilepath
            : DocumentSafety.collisionFree(wantedFilepath, exists: ArchiveIndexer.fileOrPlaceholderExists)

        if !isCrossProviderMove {
            try await archiveProvider.rename(from: url, to: newFilepath)
        } else {
            let documentData = try await documentProvider.fetch(url: url)
            try await archiveProvider.save(data: documentData, at: newFilepath)
            // The original goes only after the copy was read back and matches.
            try DocumentSafety.verifyCopy(of: documentData, at: newFilepath)
            if !SafetySwitch.keepOriginals {
                try await documentProvider.delete(url: url)
            }
        }

        // save file tags
        if shouldUpdatePdfMetadata,
           !document.tags.isEmpty {
            let tags = document.tags.sorted()

            // write pdf metadata
            if let pdfDocument = PDFDocument(url: newFilepath) {
                var attributes = pdfDocument.documentAttributes ?? [:]
                attributes[PDFDocumentAttribute.keywordsAttribute] = tags
                pdfDocument.documentAttributes = attributes

                // `write(to:)` streams into the file itself; a crash would leave the document truncated.
                do {
                    guard let data = pdfDocument.dataRepresentation() else { throw DocumentSafetyError.copyVerificationFailed }
                    try data.write(to: newFilepath, options: .atomic)
                } catch {
                    Logger.archiveStore.error("Failed to write PDF metadata", metadata: ["error": "\(LogRedact.describe(error))"])
                }
            }

            // write finder tags
            try await newFilepath.setFileTags(tags)
        }
    }

    public func delete(url originalUrl: URL) async throws {
        await waitForSwitch()
        let url = currentURL(of: originalUrl)
        try DocumentSafety.ensureAvailable(url, for: .moveOrDelete)
        let provider = try await getProvider(for: url)
        try await provider.delete(url: url)
    }

    public func reloadArchiveDocuments() async throws {
        await waitForSwitch()
        try await reloadArchive()
    }

    func reload(archiveFolder: URL, untaggedFolder: URL) async {
        #if os(macOS)
        let untaggedFolders = [untaggedFolder, observedFolderURL].compactMap(\.self)
        #else
        let untaggedFolders = [untaggedFolder]
        #endif

        await update(archiveFolder: archiveFolder, untaggedFolders: untaggedFolders)
    }

    private func isTagged(_ url: URL) -> Bool {

        // Could document be found in the untagged folder?
        guard !untaggedFolders.contains(where: { url.isUnder($0) }) else { return false }

        // Exactly one "--", as `Document.parseFilename` demands for the specification: a second one
        // would otherwise reach the archive as a tagged document with an empty specification.
        guard url.lastPathComponent.components(separatedBy: "--").count == 2,
            url.lastPathComponent.contains("__"),
            !url.lastPathComponent.lowercased().contains(Document.datePlaceholder.lowercased()),
            !url.lastPathComponent.lowercased().contains(Document.descriptionPlaceholder.lowercased()),
            !url.lastPathComponent.lowercased().contains(Document.tagPlaceholder.lowercased()) else { return false }

        return true
    }
}

#if os(iOS)
@MainActor
private final class BackgroundTaskBox {
    var identifier = UIBackgroundTaskIdentifier.invalid

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
#endif
