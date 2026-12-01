//
//  ArchiveStoreSwitchTests.swift
//  ArchiverLib
//

import ArchiverModels
import Dependencies
import Foundation
import Sharing
import Testing

@testable import ArchiverStore

/// Save, delete and the import destination wait for a running storage switch and then target the new location.
@Suite(.serialized)
struct ArchiveStoreSwitchTests {
    private let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    private var oldArchive: URL { root.appending(component: "Old") }
    private var newArchive: URL { root.appending(component: "New") }

    init() throws {
        try FileManager.default.createDirectory(at: oldArchive.appending(component: "untagged"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newArchive.appending(component: "untagged"), withIntermediateDirectories: true)
    }

    /// A store whose switch pauses in `prepareTarget` until `gate` is signalled.
    private func makeStore(gate: DispatchSemaphore) async -> (ArchiveStore, Shared<StorageType?>) {
        let storage = Shared<StorageType?>(value: .local(oldArchive))
        let manager = PathManager(archivePathType: storage, prepareTarget: { _ in gate.wait() })
        let store = await withDependencies {
            $0.archiveIndexer.setObservedRoots = { _ in 0 }
            $0.archiveIndexer.reconcile = { _, _, _, _ in }
        } operation: {
            let store = ArchiveStore(pathManager: manager)
            await store.update(archiveFolder: oldArchive, untaggedFolders: [oldArchive.appending(component: "untagged")])
            return store
        }
        return (store, storage)
    }

    private func waitUntilSwitching(_ store: ArchiveStore) async {
        while await !store.isSwitchingStorage { await Task.yield() }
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
    func theImportDestinationWaitsAndIsTheNewUntaggedFolder() async throws {
        let gate = DispatchSemaphore(value: 0)
        let (store, storage) = await makeStore(gate: gate)
        let switching = Task { try await store.update(with: .local(newArchive)) }
        await waitUntilSwitching(store)

        let finished = Flag()
        let destination = Task {
            defer { finished.set() }
            return try await store.getUntaggedUrl()
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!finished.isSet)
        gate.signal()
        try await switching.value

        let url = try await destination.value
        #expect(url.standardizedFileURL.path == newArchive.appending(component: "untagged").standardizedFileURL.path)
        #expect(storage.wrappedValue == .local(newArchive))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSaveWaitsAndWritesIntoTheNewArchive() async throws {
        let gate = DispatchSemaphore(value: 0)
        let (store, _) = await makeStore(gate: gate)
        let file = newArchive.appending(path: "untagged/new.pdf")
        try Data("new".utf8).write(to: file)
        let switching = Task { try await store.update(with: .local(newArchive)) }
        await waitUntilSwitching(store)

        let saving = Task { try await store.save(document(at: file), shouldUpdatePdfMetadata: false) }
        try await Task.sleep(for: .milliseconds(200))
        gate.signal()
        try await switching.value
        try await saving.value

        let years = try FileManager.default.contentsOfDirectory(atPath: newArchive.path).filter { $0.allSatisfy(\.isNumber) }
        #expect(years.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: oldArchive.path).allSatisfy { !$0.allSatisfy(\.isNumber) })
    }

    @Test(.timeLimit(.minutes(1)))
    func aSaveWithAPreSwitchURLIsRemappedToTheMovedDocument() async throws {
        let gate = DispatchSemaphore(value: 0)
        let (store, _) = await makeStore(gate: gate)
        let before = oldArchive.appending(path: "untagged/scan.pdf")
        try Data("scan".utf8).write(to: before)
        let switching = Task { try await store.update(with: .local(newArchive)) }
        await waitUntilSwitching(store)

        // the tagging form still holds the URL from before the switch
        let saving = Task { try await store.save(document(at: before), shouldUpdatePdfMetadata: false) }
        try await Task.sleep(for: .milliseconds(200))
        gate.signal()
        try await switching.value
        try await saving.value

        let year = try #require(try FileManager.default.contentsOfDirectory(atPath: newArchive.path).first { $0.allSatisfy(\.isNumber) })
        let tagged = try FileManager.default.contentsOfDirectory(atPath: newArchive.appending(component: year).path)
        #expect(tagged.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: newArchive.appending(component: "untagged").path).isEmpty)
    }

    @Test
    func aMissingProviderErrorIsLocalized() {
        // locale independent: same lookup as the code under test
        #expect(ArchiveStore.Error.providerNotFound.errorDescription == StorageSwitchError.documentMoved.errorDescription)
        #expect(ArchiveStore.Error.providerNotFound.errorDescription?.isEmpty == false)
        #expect(ArchiveStore.Error.providerNotFound.failureReason?.isEmpty == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDeleteWaitsAndRemovesTheDocumentAtTheNewLocation() async throws {
        let gate = DispatchSemaphore(value: 0)
        let (store, _) = await makeStore(gate: gate)
        let moved = newArchive.appending(path: "untagged/moved.pdf")
        try Data("moved".utf8).write(to: moved)
        let switching = Task { try await store.update(with: .local(newArchive)) }
        await waitUntilSwitching(store)

        let deleting = Task { try await store.delete(url: moved) }
        try await Task.sleep(for: .milliseconds(200))
        gate.signal()
        try await switching.value
        try await deleting.value

        #expect(!FileManager.default.fileExists(atPath: moved.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondSwitchIsRefusedWhileOneRuns() async throws {
        let gate = DispatchSemaphore(value: 0)
        let (store, _) = await makeStore(gate: gate)
        let switching = Task { try await store.update(with: .local(newArchive)) }
        await waitUntilSwitching(store)

        await #expect(throws: StorageSwitchError.switchInProgress) { try await store.update(with: .local(root.appending(component: "Third"))) }
        gate.signal()
        try await switching.value
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingTheSwitchMapsToTheLocalizedInterruption() async throws {
        let storage = Shared<StorageType?>(value: .local(oldArchive))
        let manager = PathManager(archivePathType: storage, prepareTarget: { _ in withUnsafeCurrentTask { $0?.cancel() } })

        let error = await #expect(throws: StorageSwitchError.self) { try await manager.setArchiveUrl(with: .local(newArchive)) }

        #expect(error == .interrupted)
        #expect(error?.errorDescription?.isEmpty == false)
        #expect(error?.failureReason?.isEmpty == false)
        #expect(storage.wrappedValue == .local(oldArchive))
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
