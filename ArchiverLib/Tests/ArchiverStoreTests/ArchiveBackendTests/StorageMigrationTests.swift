//
//  StorageMigrationTests.swift
//  ArchiverLib
//

import ArchiverModels
import Foundation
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
            migration.write = { data, url in
                if url.lastPathComponent == failingName { throw CocoaError(.fileWriteOutOfSpace) }
                try data.write(to: url, options: .atomic)
            }
        }
        return migration
    }

    @Test
    func normalSwitchMovesEveryDocumentAndRemovesEmptyFolders() throws {
        try put("2024-01-01--a__x.pdf", in: "2024")
        try put("2023-01-01--b__x.pdf", in: "2023")
        try put("scan.pdf", in: "untagged")
        try put(".DS_Store", in: "2024")
        try put("note.txt", in: "inbox")

        try migration().preflight(archive: oldArchive)
        try migration().migrate(from: oldArchive, to: newArchive)

        #expect(try String(contentsOf: newArchive.appending(path: "2024/2024-01-01--a__x.pdf"), encoding: .utf8) == "2024-01-01--a__x.pdf")
        #expect(exists(newArchive.appending(path: "2023/2023-01-01--b__x.pdf")))
        #expect(exists(newArchive.appending(path: "untagged/scan.pdf")))
        #expect(!exists(oldArchive.appending(path: "2024")))
        #expect(!exists(oldArchive.appending(path: "2023")))
        #expect(!exists(oldArchive.appending(path: "untagged")))
        // not an archive folder: untouched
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
        // the caller never reaches `migrate`; everything is still in place
        #expect(exists(oldArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
        #expect(!exists(newArchive.appending(path: "2024")))
    }

    @Test
    func aCollisionGetsASuffixAndNothingIsOverwritten() throws {
        try put("2024-01-01--a__x.pdf", in: "2024", contents: "old archive")
        let existing = try put("2024-01-01--a__x.pdf", in: "2024", at: newArchive, contents: "new archive")

        try migration().migrate(from: oldArchive, to: newArchive)

        #expect(try String(contentsOf: existing, encoding: .utf8) == "new archive")
        let suffixed = newArchive.appending(path: "2024/2024-01-01--a-2__x.pdf")
        #expect(try String(contentsOf: suffixed, encoding: .utf8) == "old archive")
        #expect(!exists(oldArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
    }

    @Test
    func anIdenticalLeftoverCopyIsNotDuplicated() throws {
        try put("2024-01-01--a__x.pdf", in: "2024", contents: "same")
        try put("2024-01-01--a__x.pdf", in: "2024", at: newArchive, contents: "same")

        try migration().migrate(from: oldArchive, to: newArchive)

        let files = try FileManager.default.contentsOfDirectory(atPath: newArchive.appending(component: "2024").path)
        #expect(files == ["2024-01-01--a__x.pdf"])
        #expect(!exists(oldArchive.appending(path: "2024")))
    }

    @Test
    func aFailureStopsKeepsTheRestInPlaceAndLosesNothing() throws {
        try put("2022-01-01--a__x.pdf", in: "2022")
        try put("2023-01-01--b__x.pdf", in: "2023")
        try put("2024-01-01--c__x.pdf", in: "2024")

        let error = #expect(throws: StorageSwitchError.self) {
            try migration(failing: "2023-01-01--b__x.pdf").migrate(from: oldArchive, to: newArchive)
        }

        #expect(error == .moveFailed(failedNames: ["2023-01-01--b__x.pdf"], moved: 1, remaining: 2))
        // moved and verified before the failure
        #expect(exists(newArchive.appending(path: "2022/2022-01-01--a__x.pdf")))
        #expect(!exists(oldArchive.appending(path: "2022/2022-01-01--a__x.pdf")))
        // the failed and the not yet moved document are still at the source, no partial copy at the target
        #expect(exists(oldArchive.appending(path: "2023/2023-01-01--b__x.pdf")))
        #expect(exists(oldArchive.appending(path: "2024/2024-01-01--c__x.pdf")))
        #expect(!exists(newArchive.appending(path: "2023/2023-01-01--b__x.pdf")))
        #expect(!exists(newArchive.appending(path: "2024/2024-01-01--c__x.pdf")))
    }

    @Test
    func aFolderWithRemainingFilesIsNeverDeleted() throws {
        try put("2024-01-01--a__x.pdf", in: "2024")
        try put(".keep.txt", in: "2024")

        try migration().migrate(from: oldArchive, to: newArchive)

        #expect(exists(newArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
        #expect(exists(oldArchive.appending(path: "2024/.keep.txt")))
    }

    @Test
    func aHiddenPDFIsMovedButFinderMetadataIsNot() throws {
        try put(".hidden__x.pdf", in: "2024")
        try put(".DS_Store", in: "2024")

        try migration().migrate(from: oldArchive, to: newArchive)

        #expect(exists(newArchive.appending(path: "2024/.hidden__x.pdf")))
        #expect(!exists(newArchive.appending(path: "2024/.DS_Store")))
        // only Finder metadata was left, so the emptied folder is removed
        #expect(!exists(oldArchive.appending(path: "2024")))
    }

    @Test
    func keepingOriginalsLeavesTheSourceInPlace() throws {
        try put("2024-01-01--a__x.pdf", in: "2024")

        try StorageMigration(keepOriginals: true, startDownload: { _ in }).migrate(from: oldArchive, to: newArchive)

        #expect(exists(newArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
        #expect(exists(oldArchive.appending(path: "2024/2024-01-01--a__x.pdf")))
    }
}

private final class LockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    var urls: [URL] { lock.withLock { stored } }
    func append(_ url: URL) { lock.withLock { stored.append(url) } }
}
