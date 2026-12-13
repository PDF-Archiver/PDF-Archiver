//
//  StorageMigrationTests.swift
//  ArchiverLib
//

import ArchiverModels
import Foundation
import Sharing
import Testing

@testable import ArchiverStore

/// Switching the storage location must never lose, overwrite or silently leave behind a document.
@Suite
struct StorageMigrationTests {
    private let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    private var oldArchive: URL { root.appending(component: "Old") }
    private var newArchive: URL { root.appending(component: "New") }

    init() throws {
        try FileManager.default.createDirectory(at: oldArchive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newArchive, withIntermediateDirectories: true)
    }

    @discardableResult
    private func put(_ name: String, in folder: String, at base: URL? = nil, contents: String? = nil) throws -> URL {
        let folderUrl = (base ?? oldArchive).appending(component: folder)
        try FileManager.default.createDirectory(at: folderUrl, withIntermediateDirectories: true)
        let url = folderUrl.appending(component: name)
        try Data((contents ?? name).utf8).write(to: url)
        return url
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func migration(failing failingName: String? = nil) -> StorageMigration {
        var migration = StorageMigration(keepOriginals: false, startDownload: { _ in })
        if let failingName {
            migration.copy = { source, target in
                if source.lastPathComponent == failingName { throw CocoaError(.fileWriteOutOfSpace) }
                try FileManager.default.copyItem(at: source, to: target)
            }
        }
        return migration
    }

    @discardableResult
    private func run(_ migration: StorageMigration, to target: URL? = nil, onSwitch: () -> Void = {}) throws -> Int {
        try migration.migrate(from: oldArchive, to: target ?? newArchive, switchPath: onSwitch).remaining
    }

    @Test
    func normalSwitchMovesEveryDocumentAndRemovesEmptyFolders() throws {
        try put("2024-01-01--a__x.pdf", in: "2024")
        try put("2023-01-01--b__x.pdf", in: "2023")
        try put("scan.pdf", in: "untagged")
        try put(".DS_Store", in: "2024")
        try put("note.txt", in: "inbox")

        try migration().preflight(archive: oldArchive)
        var switched = false
        let leftover = try run(migration(), onSwitch: { switched = true })

        #expect(switched)
        #expect(leftover == 0)
        #expect(try String(contentsOf: newArchive.appending(path: "2024/2024-01-01--a__x.pdf"), encoding: .utf8) == "2024-01-01--a__x.pdf")
        #expect(exists(newArchive.appending(path: "2023/2023-01-01--b__x.pdf")))
        #expect(exists(newArchive.appending(path: "untagged/scan.pdf")))
        #expect(!exists(oldArchive.appending(path: "2024")))
        #expect(!exists(oldArchive.appending(path: "2023")))
        #expect(!exists(oldArchive.appending(path: "untagged")))
        // not a document: untouched
        #expect(exists(oldArchive.appending(path: "inbox/note.txt")))
    }

    @Test
    func aPlaceholderRefusesTheSwitch() throws {
        try put("2024-01-01--a__x.pdf", in: "2024")
        try put(".2024-02-02--b__x.pdf.icloud", in: "2024")
        let requested = LockedURLs()
        var migration = migration()
        migration.startDownload = { requested.append($0) }

        let error = #expect(throws: StorageSwitchError.self) {
            try migration.preflight(archive: oldArchive)
        }

        #expect(error == .sourceNotReady(notDownloaded: 1, conflicted: 0))
        #expect(requested.urls.map(\.lastPathComponent) == ["2024-02-02--b__x.pdf"])
        #expect(exists(oldArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
    }

    @Test
    func aPDFOutsideTheYearFoldersIsCountedAndMovedWithItsPath() throws {
        try put("loose.pdf", in: "Misc/Sub")
        try put("loose.txt", in: "Misc")
        try run(migration())

        #expect(exists(newArchive.appending(path: "Misc/Sub/loose.pdf")))
        #expect(exists(oldArchive.appending(path: "Misc/Sub/loose.pdf")) == false)
        #expect(exists(oldArchive.appending(path: "Misc/loose.txt")))

        try put(".gone.pdf.icloud", in: "Misc")
        let error = #expect(throws: StorageSwitchError.self) { try migration().preflight(archive: oldArchive) }
        #expect(error == .sourceNotReady(notDownloaded: 1, conflicted: 0))
    }

    @Test
    func aCollisionGetsASuffixAndNothingIsOverwritten() throws {
        try put("2024-01-01--a__x.pdf", in: "2024", contents: "old archive")
        let existing = try put("2024-01-01--a__x.pdf", in: "2024", at: newArchive, contents: "new archive")

        try run(migration())

        #expect(try String(contentsOf: existing, encoding: .utf8) == "new archive")
        let suffixed = newArchive.appending(path: "2024/2024-01-01--a-2__x.pdf")
        #expect(try String(contentsOf: suffixed, encoding: .utf8) == "old archive")
        #expect(!exists(oldArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
    }

    @Test
    func theOutcomeMapsEveryOldURLToItsNewOneIncludingSuffixes() throws {
        let source = try put("2024-01-01--a__x.pdf", in: "2024", contents: "old archive")
        try put("2024-01-01--a__x.pdf", in: "2024", at: newArchive, contents: "new archive")

        let outcome = try migration().migrate(from: oldArchive, to: newArchive, switchPath: {})

        let target = try #require(outcome.moved[StorageMigration.key(source)])
        #expect(target.lastPathComponent == "2024-01-01--a-2__x.pdf")
        #expect(exists(target))
    }

    @Test
    func anIdenticalLeftoverCopyIsNotDuplicated() throws {
        try put("2024-01-01--a__x.pdf", in: "2024", contents: "same")
        try put("2024-01-01--a__x.pdf", in: "2024", at: newArchive, contents: "same")

        try run(migration())

        let files = try FileManager.default.contentsOfDirectory(atPath: newArchive.appending(component: "2024").path)
        #expect(files == ["2024-01-01--a__x.pdf"])
        #expect(!exists(oldArchive.appending(path: "2024")))
    }

    @Test
    func aFailureRemovesTheCopiesAndLeavesTheOldArchiveComplete() throws {
        try put("2022-01-01--a__x.pdf", in: "2022")
        try put("2023-01-01--b__x.pdf", in: "2023")
        try put("2024-01-01--c__x.pdf", in: "2024")
        var switched = false

        let error = #expect(throws: StorageSwitchError.self) {
            try run(migration(failing: "2023-01-01--b__x.pdf"), onSwitch: { switched = true })
        }

        guard case .moveFailed(let names, _)? = error else { Issue.record("unexpected \(String(describing: error))"); return }
        #expect(names == ["2023-01-01--b__x.pdf"])
        #expect(!switched)
        // folders created for the copies are removed again
        #expect(!exists(newArchive.appending(path: "2022")))
        for (folder, name) in [("2022", "2022-01-01--a__x.pdf"), ("2023", "2023-01-01--b__x.pdf"), ("2024", "2024-01-01--c__x.pdf")] {
            #expect(exists(oldArchive.appending(path: "\(folder)/\(name)")))
            #expect(!exists(newArchive.appending(path: "\(folder)/\(name)")))
        }
    }

    @Test
    func aCopyThatDoesNotMatchIsRejectedAndRemoved() throws {
        try put("2024-01-01--a__x.pdf", in: "2024", contents: "original")
        var migration = migration()
        migration.copy = { _, target in try Data("corrupt".utf8).write(to: target) }

        let error = #expect(throws: StorageSwitchError.self) { try run(migration) }

        guard case .moveFailed? = error else { Issue.record("unexpected \(String(describing: error))"); return }
        #expect(!exists(newArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
        #expect(try String(contentsOf: oldArchive.appending(path: "2024/2024-01-01--a__x.pdf"), encoding: .utf8) == "original")
    }

    @Test
    func aPlaceholderAppearingWhileCopyingStopsTheSwitch() throws {
        try put("2024-01-01--a__x.pdf", in: "2024")
        let old = oldArchive
        var migration = migration()
        migration.copy = { source, target in
            try FileManager.default.copyItem(at: source, to: target)
            try Data().write(to: old.appending(path: "2024/.late__x.pdf.icloud"))
        }
        var switched = false

        let error = #expect(throws: StorageSwitchError.self) { try run(migration, onSwitch: { switched = true }) }

        #expect(error == .sourceChanged(count: 1))
        #expect(!switched)
        #expect(exists(oldArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
        #expect(!exists(newArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
    }

    @Test
    func cancellationBetweenDocumentsRemovesTheCopies() async throws {
        try put("2023-01-01--a__x.pdf", in: "2023")
        try put("2024-01-01--b__x.pdf", in: "2024")
        var migration = migration()
        migration.copy = { source, target in
            try FileManager.default.copyItem(at: source, to: target)
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let old = oldArchive
        let new = newArchive
        let task = Task { [migration] in try migration.migrate(from: old, to: new, switchPath: {}) }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!exists(newArchive.appending(path: "2023/2023-01-01--a__x.pdf")))
        #expect(exists(oldArchive.appending(path: "2023/2023-01-01--a__x.pdf")))
    }

    @Test
    func aFolderWithRemainingFilesIsNeverDeleted() throws {
        try put("2024-01-01--a__x.pdf", in: "2024")
        try put(".keep.txt", in: "2024")

        try run(migration())

        #expect(exists(newArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
        #expect(exists(oldArchive.appending(path: "2024/.keep.txt")))
    }

    @Test
    func aHiddenPDFIsMovedButFinderMetadataIsNot() throws {
        try put(".hidden__x.pdf", in: "2024")
        try put(".DS_Store", in: "2024")

        try run(migration())

        #expect(exists(newArchive.appending(path: "2024/.hidden__x.pdf")))
        #expect(!exists(newArchive.appending(path: "2024/.DS_Store")))
        #expect(!exists(oldArchive.appending(path: "2024")))
    }

    @Test
    func keepingOriginalsLeavesTheSourceInPlace() throws {
        try put("2024-01-01--a__x.pdf", in: "2024")

        try run(StorageMigration(keepOriginals: true, startDownload: { _ in }))

        #expect(exists(newArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
        #expect(exists(oldArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
    }

    @Test
    func documentsStillAtTheOldLocationAfterTheSwitchAreReported() throws {
        try put("2024-01-01--a__x.pdf", in: "2024")
        let old = oldArchive

        // a tag or rename after the switch writes a newer version into the old folder
        let remaining = try run(migration(), onSwitch: {
            try? Data("newer".utf8).write(to: old.appending(path: "2024/2024-01-01--a__y.pdf"))
        })

        // only what the re-scan finds counts; the late file was not in the run, so it is reported and kept
        #expect(remaining == 1)
        #expect(exists(oldArchive.appending(path: "2024/2024-01-01--a__y.pdf")))
    }

    @Test
    func anUnreadableHiddenFolderOutsideTheArchiveDoesNotAbortTheWalk() throws {
        try put("2024-01-01--a__x.pdf", in: "2024")
        let trash = oldArchive.appending(component: ".Trash")
        try put("deleted.pdf", in: ".Trash")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: trash.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trash.path) }

        try migration().preflight(archive: oldArchive)
        try run(migration())

        #expect(exists(newArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
        #expect(!exists(newArchive.appending(path: ".Trash")))
    }

    // MARK: Same folder under another URL

    @Test
    func aSymlinkToTheSameFolderIsRefusedAndNothingIsDeleted() throws {
        let document = try put("2024-01-01--a__x.pdf", in: "2024", contents: "only copy")
        let link = root.appending(component: "Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: oldArchive)

        #expect(throws: StorageSwitchError.sameOrNestedLocation) { try StorageMigration.ensureDistinct(old: oldArchive, new: link) }
        // even without the location check, the copy step must not delete the only copy
        #expect(throws: StorageSwitchError.sameOrNestedLocation) { try run(migration(), to: link) }
        #expect(try String(contentsOf: document, encoding: .utf8) == "only copy")
    }

    @Test
    func aTrailingSlashIsTheSameFolder() throws {
        let document = try put("2024-01-01--a__x.pdf", in: "2024", contents: "only copy")
        let slashed = URL(filePath: oldArchive.path + "/", directoryHint: .isDirectory)

        #expect(throws: StorageSwitchError.sameOrNestedLocation) { try StorageMigration.ensureDistinct(old: oldArchive, new: slashed) }
        #expect(throws: StorageSwitchError.sameOrNestedLocation) { try run(migration(), to: slashed) }
        #expect(try String(contentsOf: document, encoding: .utf8) == "only copy")
    }

    @Test
    func nestedLocationsAreRefusedInBothDirections() throws {
        let inner = oldArchive.appending(component: "Inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)

        #expect(throws: StorageSwitchError.sameOrNestedLocation) { try StorageMigration.ensureDistinct(old: oldArchive, new: inner) }
        #expect(throws: StorageSwitchError.sameOrNestedLocation) { try StorageMigration.ensureDistinct(old: inner, new: oldArchive) }
        #expect(throws: Never.self) { try StorageMigration.ensureDistinct(old: oldArchive, new: newArchive) }
    }

    // MARK: PathManager

    private func pathManager(current: StorageType?, prepareTarget: @escaping @Sendable (StorageType) throws -> Void = { _ in }) -> (PathManager, Shared<StorageType?>) {
        let storage = Shared<StorageType?>(value: current)
        return (PathManager(archivePathType: storage, prepareTarget: prepareTarget), storage)
    }

    @Test
    func aTargetThatCannotBeStoredIsRefusedBeforeAnythingIsCopied() async throws {
        let document = try put("2024-01-01--a__x.pdf", in: "2024")
        let (manager, storage) = pathManager(current: .local(oldArchive), prepareTarget: { _ in throw CocoaError(.fileWriteNoPermission) })

        await #expect(throws: CocoaError.self) { try await manager.setArchiveUrl(with: .local(newArchive)) }

        #expect(storage.wrappedValue == .local(oldArchive))
        #expect(exists(document))
        #expect(!exists(newArchive.appending(path: "2024")))
    }

    @Test
    func theNewPathIsPersistedOnlyAfterASuccessfulSwitch() async throws {
        try put("2024-01-01--a__x.pdf", in: "2024")
        let (manager, storage) = pathManager(current: .local(oldArchive))

        try await manager.setArchiveUrl(with: .local(newArchive))

        #expect(storage.wrappedValue == .local(newArchive))
        #expect(exists(newArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
    }

    @Test
    func aRefusedSwitchKeepsTheOldPathAndARetryWorks() async throws {
        try put("2024-01-01--a__x.pdf", in: "2024")
        let placeholder = try put(".b__x.pdf.icloud", in: "2024")
        let (manager, storage) = pathManager(current: .local(oldArchive))

        await #expect(throws: StorageSwitchError.self) { try await manager.setArchiveUrl(with: .local(newArchive)) }
        #expect(storage.wrappedValue == .local(oldArchive))
        #expect(!exists(newArchive.appending(path: "2024")))

        // the download finished
        try FileManager.default.removeItem(at: placeholder)
        try put("b__x.pdf", in: "2024")
        try await manager.setArchiveUrl(with: .local(newArchive))

        #expect(storage.wrappedValue == .local(newArchive))
        #expect(exists(newArchive.appending(path: "2024/b__x.pdf")))
    }

    @Test
    func theSameFolderUnderAnotherURLKeepsTheOldPath() async throws {
        let document = try put("2024-01-01--a__x.pdf", in: "2024", contents: "only copy")
        let link = root.appending(component: "Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: oldArchive)
        let (manager, storage) = pathManager(current: .local(oldArchive))

        await #expect(throws: StorageSwitchError.sameOrNestedLocation) { try await manager.setArchiveUrl(with: .local(link)) }

        #expect(storage.wrappedValue == .local(oldArchive))
        #expect(try String(contentsOf: document, encoding: .utf8) == "only copy")
    }

    @Test
    func pickingTheCurrentFolderAgainIsRefusedAndNothingMoves() async throws {
        let document = try put("2024-01-01--a__x.pdf", in: "2024", contents: "only copy")
        let (manager, storage) = pathManager(current: .local(oldArchive))

        await #expect(throws: StorageSwitchError.sameOrNestedLocation) { try await manager.setArchiveUrl(with: .local(oldArchive)) }

        #expect(storage.wrappedValue == .local(oldArchive))
        #expect(try String(contentsOf: document, encoding: .utf8) == "only copy")
    }

    @Test
    func anUnreachableCustomFolderIsNotReplacedByAnEmptyArchive() async throws {
        let missing = root.appending(component: "Unplugged")
        let (manager, storage) = pathManager(current: .local(missing))

        await #expect(throws: StorageSwitchError.sourceUnreachable) { try await manager.setArchiveUrl(with: .local(newArchive)) }

        #expect(storage.wrappedValue == .local(missing))
    }
}

private final class LockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    var urls: [URL] { lock.withLock { stored } }
    func append(_ url: URL) { lock.withLock { stored.append(url) } }
}
