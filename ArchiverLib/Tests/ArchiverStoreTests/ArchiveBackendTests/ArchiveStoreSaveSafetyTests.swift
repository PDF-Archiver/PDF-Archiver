//
//  ArchiveStoreSaveSafetyTests.swift
//  ArchiverLib
//

import ArchiverModels
import Dependencies
import Foundation
import Testing

@testable import ArchiverStore

/// Saving a tagged document must never replace another document or touch an incomplete one.
@Suite
struct ArchiveStoreSaveSafetyTests {
    private let archiveFolder: URL
    private let untagged: URL

    init() throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        archiveFolder = root.appending(component: "Archive")
        untagged = archiveFolder.appending(component: "untagged")
        try FileManager.default.createDirectory(at: untagged, withIntermediateDirectories: true)
    }

    private func makeStore() async -> ArchiveStore {
        await withDependencies {
            $0.archiveIndexer.setObservedRoots = { _ in 0 }
            $0.archiveIndexer.reconcile = { _, _, _, _ in }
        } operation: {
            let store = ArchiveStore()
            await store.update(archiveFolder: archiveFolder, untaggedFolders: [untagged])
            return store
        }
    }

    private func document(at url: URL) -> Document {
        Document(id: 1,
                 rootKey: "r",
                 url: url,
                 date: Date(timeIntervalSince1970: 1_700_000_000),
                 specification: "invoice",
                 tags: ["tag"],
                 isTagged: false,
                 sizeInBytes: 1,
                 downloadStatus: 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func savingOntoATakenNameKeepsBothDocuments() async throws {
        let store = await makeStore()
        let first = untagged.appending(component: "first.pdf")
        let second = untagged.appending(component: "second.pdf")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)

        try await store.save(document(at: first), shouldUpdatePdfMetadata: false)
        try await store.save(document(at: second), shouldUpdatePdfMetadata: false)

        let year = try #require(try FileManager.default.contentsOfDirectory(at: archiveFolder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.count == 4 })
        let files = try FileManager.default.contentsOfDirectory(at: year, includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        let contents = Set(try files.map { try String(contentsOf: $0, encoding: .utf8) })
        #expect(contents == ["first", "second"])
        #expect(files.contains { $0.lastPathComponent.contains("invoice-2__tag") })
    }

    @Test(.timeLimit(.minutes(1)))
    func aDocumentWithOnlyAnICloudPlaceholderIsNotMoved() async throws {
        let store = await makeStore()
        let evicted = untagged.appending(component: "evicted.pdf")
        let placeholder = untagged.appending(component: ".evicted.pdf.icloud")
        try Data().write(to: placeholder)

        await #expect(throws: DocumentSafetyError.notFullyDownloaded) {
            try await store.save(document(at: evicted), shouldUpdatePdfMetadata: false)
        }
        await #expect(throws: DocumentSafetyError.notFullyDownloaded) {
            try await store.delete(url: evicted)
        }
        #expect(FileManager.default.fileExists(atPath: placeholder.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func nothingWritesIntoTheArchiveWhileAStorageSwitchRuns() async throws {
        let store = await makeStore()
        let file = untagged.appending(component: "first.pdf")
        try Data("first".utf8).write(to: file)
        await store.setSwitchingStorageForTesting(true)

        await #expect(throws: StorageSwitchError.switchInProgress) { try await store.save(document(at: file), shouldUpdatePdfMetadata: false) }
        await #expect(throws: StorageSwitchError.switchInProgress) { try await store.delete(url: file) }
        await #expect(throws: StorageSwitchError.switchInProgress) { _ = try await store.getUntaggedUrl() }
        #expect(FileManager.default.fileExists(atPath: file.path))

        // a concurrent update must not reinstall providers for another folder
        let before = await store.archiveFolder
        await store.update(archiveFolder: archiveFolder.appending(component: "Other"), untaggedFolders: [])
        #expect(await store.archiveFolder == before)
    }
}
