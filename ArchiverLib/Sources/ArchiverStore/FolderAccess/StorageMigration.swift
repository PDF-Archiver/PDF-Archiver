//
//  StorageMigration.swift
//  ArchiverLib
//

import ArchiverDatabase
import ArchiverModels
import Foundation
import Logging
import Shared

/// Moves the archive to another storage location in two phases, so the old archive stays complete until every document is verified.
///
/// 1. Copy and verify every document; any failure removes this run's copies again.
/// 2. Re-scan the old archive; anything not accounted for aborts the switch.
/// 3. The caller persists the new location.
/// 4. The sources are deleted; a failure here only leaves duplicates at the old location.
struct StorageMigration: Log, Sendable {

    var keepOriginals: Bool = SafetySwitch.keepOriginals
    /// Asks iCloud for the full document; fire and forget, because it can wait on the daemon for minutes.
    var startDownload: @Sendable (URL) -> Void = { url in
        Task.detached { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
    }
    /// Keeps Finder tags, extended attributes and dates, and clones on APFS.
    var copy: @Sendable (URL, URL) throws -> Void = { source, target in
        try FileManager.default.copyItem(at: source, to: target)
    }

    /// What a finished switch did: how many documents are still at the old location and where each moved one went.
    struct Outcome {
        var remaining = 0
        /// Old document path (see ``key(_:)``) to its URL at the new location, collision suffixes included.
        var moved: [String: URL] = [:]
    }

    /// A path that is the same for `/var/...` and `/private/var/...`.
    static func key(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        return path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    private struct Scan {
        var documents: [URL] = []
        var placeholders: [URL] = []
    }

    // MARK: Locations

    /// Throws when both roots are the same folder (also under another URL) or one lies inside the other.
    static func ensureDistinct(old: URL, new: URL) throws {
        let oldPath = canonical(old).path
        let newPath = canonical(new).path
        let oldPrefix = oldPath.hasSuffix("/") ? oldPath : oldPath + "/"
        let newPrefix = newPath.hasSuffix("/") ? newPath : newPath + "/"
        if oldPath == newPath || oldPrefix.hasPrefix(newPrefix) || newPrefix.hasPrefix(oldPrefix) || isSameItem(old, new) {
            throw StorageSwitchError.sameOrNestedLocation
        }
    }

    /// The real path: unlike `resolvingSymlinksInPath` it keeps `/private`, which the file enumerator returns too.
    static func canonical(_ url: URL) -> URL {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(url.path, &buffer) != nil else { return url.standardizedFileURL }
        return URL(filePath: String(cString: buffer), directoryHint: .isDirectory)
    }

    /// `true` when both URLs name the same file on the same volume.
    static func isSameItem(_ lhs: URL, _ rhs: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey, .volumeIdentifierKey]
        guard let left = try? lhs.resourceValues(forKeys: keys),
              let right = try? rhs.resourceValues(forKeys: keys),
              let leftFile = left.fileResourceIdentifier as? NSObject,
              let rightFile = right.fileResourceIdentifier as? NSObject,
              let leftVolume = left.volumeIdentifier as? NSObject,
              let rightVolume = right.volumeIdentifier as? NSObject else { return false }
        return leftFile.isEqual(rightFile) && leftVolume.isEqual(rightVolume)
    }

    // MARK: Preflight

    /// Throws ``StorageSwitchError/sourceNotReady(notDownloaded:conflicted:)`` unless every document is complete and local.
    func preflight(archive: URL) throws {
        let scan = try scan(archive)
        var notDownloaded = scan.placeholders.count
        var conflicted = 0
        scan.placeholders.forEach(startDownload)
        for url in scan.documents {
            do {
                try DocumentSafety.ensureAvailable(url, for: .rewrite)
            } catch DocumentSafetyError.notFullyDownloaded {
                notDownloaded += 1
                startDownload(url)
                continue
            }
            if (try? DocumentSafety.ensureNoConflicts(url)) == nil {
                conflicted += 1
            }
        }
        if notDownloaded > 0 || conflicted > 0 {
            throw StorageSwitchError.sourceNotReady(notDownloaded: notDownloaded, conflicted: conflicted)
        }
    }

    // MARK: Move

    /// Copies everything, calls `switchPath` once all copies are verified and only then deletes the sources.
    /// - Returns: the documents still at the old location afterwards and the old-to-new URL of every moved one.
    func migrate(from oldArchive: URL, to newArchive: URL, switchPath: () -> Void) throws -> Outcome {
        let base = Self.canonical(oldArchive)
        let documents = try scan(oldArchive).documents

        var written: [URL] = []
        var createdFolders: [URL] = []
        var accounted = Set<String>()
        var outcome = Outcome()
        func rollback() {
            for url in written { try? FileManager.default.removeItem(at: url) }
            // Deepest first; `contentsOfDirectory` guards that only empty folders are removed.
            for folder in createdFolders.reversed() where (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
        }

        for source in documents {
            do {
                try Task.checkCancellation()
                let target = try copyVerified(source, base: base, newArchive: newArchive, written: &written, createdFolders: &createdFolders)
                accounted.insert(source.path)
                outcome.moved[Self.key(source)] = target
            } catch {
                rollback()
                throw Self.userFacing(error, documentName: source.lastPathComponent)
            }
        }

        // Anything that appeared (or was missed) while copying would be lost by the switch.
        let after: Scan
        do {
            after = try scan(oldArchive)
        } catch {
            rollback()
            throw Self.userFacing(error, documentName: oldArchive.lastPathComponent)
        }
        let unaccounted = after.placeholders.count + after.documents.filter { !accounted.contains($0.path) }.count
        guard unaccounted == 0 else {
            rollback()
            throw StorageSwitchError.sourceChanged(count: unaccounted)
        }

        switchPath()

        guard !keepOriginals else { return outcome }
        for source in documents {
            do {
                try FileManager.default.removeItem(at: source)
            } catch {
                log.error("Failed to delete a source after the switch", metadata: ["error": "\(LogRedact.describe(error))"])
            }
        }
        for folder in archiveFolders(in: base) {
            pruneEmptyFolders(folder)
        }
        // Not a duplicate count: a tag or rename after the switch may have left a newer version here.
        if let remaining = try? scan(oldArchive) {
            outcome.remaining = remaining.documents.count + remaining.placeholders.count
        } else {
            outcome.remaining = documents.count
        }
        return outcome
    }

    private func copyVerified(_ source: URL, base: URL, newArchive: URL, written: inout [URL], createdFolders: inout [URL]) throws -> URL {
        let fileManager = FileManager.default
        try DocumentSafety.ensureRewritable(source)

        let relativePath = String(source.path.dropFirst(base.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let wanted = newArchive.appending(path: relativePath, directoryHint: .notDirectory)
        var missing: [URL] = []
        var folder = wanted.deletingLastPathComponent()
        while !fileManager.directoryExists(at: folder), folder.path != "/" {
            missing.append(folder)
            folder = folder.deletingLastPathComponent()
        }
        try fileManager.createFolderIfNotExists(wanted.deletingLastPathComponent())
        createdFolders.append(contentsOf: missing.reversed())

        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        var target = wanted
        if ArchiveIndexer.fileOrPlaceholderExists(wanted) {
            // The same file under another URL: deleting the "source" afterwards would delete the only copy.
            if Self.isSameItem(source, wanted) { throw StorageSwitchError.sameOrNestedLocation }
            // A duplicate left by an earlier run is already the verified copy.
            if (try? Data(contentsOf: wanted, options: .mappedIfSafe)) == data { return wanted }
            target = DocumentSafety.collisionFree(wanted, exists: ArchiveIndexer.fileOrPlaceholderExists)
        }
        try copy(source, target)
        written.append(target)
        try DocumentSafety.verifyCopy(of: data, at: target)
        return target
    }

    private static func userFacing(_ error: any Error, documentName: String) -> any Error {
        switch error {
        case is CancellationError, is StorageSwitchError:
            return error

        case DocumentSafetyError.notFullyDownloaded:
            return StorageSwitchError.sourceNotReady(notDownloaded: 1, conflicted: 0)

        case DocumentSafetyError.hasConflictVersions:
            return StorageSwitchError.sourceNotReady(notDownloaded: 0, conflicted: 1)

        default:
            return StorageSwitchError.moveFailed(failedNames: [documentName], reason: error.localizedDescription)
        }
    }

    // MARK: Scanning

    private func archiveFolders(in base: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.hasDirectoryPath && Self.isArchiveFolder($0.lastPathComponent) }
    }

    private static func isArchiveFolder(_ name: String) -> Bool {
        name.isNumeric || name == "untagged"
    }

    /// Every document below the archive root, hidden files included: `skipsHiddenFiles` would drop the `.icloud` placeholders.
    /// A walk error aborts instead of silently skipping part of the archive.
    private func scan(_ archive: URL) throws -> Scan {
        let base = Self.canonical(archive)
        guard FileManager.default.directoryExists(at: base) else { return Scan() }

        var walkError: (any Error)?
        let basePath = base.path
        func topFolder(of url: URL) -> String {
            String(url.path.dropFirst(basePath.count)).split(separator: "/").first.map(String.init) ?? ""
        }
        // Hidden system folders (.Trash, .Spotlight-V100, ...) outside the year and untagged folders are no archive content.
        func isIgnorable(_ url: URL) -> Bool {
            guard !Self.isArchiveFolder(topFolder(of: url)) else { return false }
            return String(url.path.dropFirst(basePath.count)).split(separator: "/").contains { $0.hasPrefix(".") && !$0.hasSuffix(".icloud") }
        }
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants], errorHandler: { url, error in
            if isIgnorable(url) { return true }
            walkError = error
            return false
        }) else { return Scan() }

        var scan = Scan()
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if url.lastPathComponent.hasPrefix("."), !Self.isArchiveFolder(topFolder(of: url)) {
                    enumerator.skipDescendants()
                }
                continue
            }
            let top = topFolder(of: url)
            let inArchiveFolder = Self.isArchiveFolder(top) && url.deletingLastPathComponent() != base
            classify(url, inArchiveFolder: inArchiveFolder, into: &scan)
        }
        if let walkError { throw walkError }
        scan.documents.sort { $0.path < $1.path }
        return scan
    }

    private func classify(_ url: URL, inArchiveFolder: Bool, into scan: inout Scan) {
        let name = url.lastPathComponent
        let isPDF = url.pathExtension.lowercased() == "pdf"

        guard name.hasPrefix(".") else {
            // Outside the year and untagged folders only PDFs count as archive documents.
            if inArchiveFolder || isPDF { scan.documents.append(url) }
            return
        }
        if name.hasSuffix(".icloud"), name.count > ".icloud".count + 1 {
            let original = URL(filePath: String(name.dropFirst().dropLast(".icloud".count)))
            if inArchiveFolder || original.pathExtension.lowercased() == "pdf" {
                scan.placeholders.append(url.deletingLastPathComponent().appending(path: original.lastPathComponent, directoryHint: .notDirectory))
            }
            return
        }
        // Other hidden files (.DS_Store, ._*, ...) are no documents, but a hidden PDF is.
        if inArchiveFolder, isPDF, !name.hasPrefix("._") { scan.documents.append(url) }
    }

    /// Removes `folder` and its subfolders only when nothing but Finder metadata is left in them.
    @discardableResult
    private func pruneEmptyFolders(_ folder: URL) -> Bool {
        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return false }
        var isEmpty = true
        for child in children {
            if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if !pruneEmptyFolders(child) { isEmpty = false }
            } else if child.lastPathComponent == ".DS_Store" {
                try? fileManager.removeItem(at: child)
            } else {
                isEmpty = false
            }
        }
        guard isEmpty else { return false }
        return (try? fileManager.removeItem(at: folder)) != nil
    }
}
