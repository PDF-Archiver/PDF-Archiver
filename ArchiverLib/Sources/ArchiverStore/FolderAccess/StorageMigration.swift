//
//  StorageMigration.swift
//  ArchiverLib
//

import ArchiverDatabase
import ArchiverModels
import Foundation
import Logging
import Shared

/// Moves the archive's year and untagged folders to another storage location, one document at a time.
///
/// A document is copied, read back and compared, and only then is its source deleted. Nothing is
/// ever overwritten and a folder is only removed once it is empty.
struct StorageMigration: Log, Sendable {

    var keepOriginals: Bool = SafetySwitch.keepOriginals
    /// Asks iCloud for the full document; fire and forget, because it can wait on the daemon for minutes.
    var startDownload: @Sendable (URL) -> Void = { url in
        Task.detached { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
    }
    var write: @Sendable (Data, URL) throws -> Void = { data, url in try data.write(to: url, options: .atomic) }

    private enum Entry {
        case document(URL)
        /// `.<name>.icloud`: the document exists only in the cloud; `original` is where it will be once downloaded.
        case placeholder(original: URL)
        case ignored
    }

    // MARK: Preflight

    /// Throws ``StorageSwitchError/sourceNotReady(notDownloaded:conflicted:)`` unless every document is complete and local.
    func preflight(archive: URL) throws {
        var notDownloaded = 0
        var conflicted = 0
        for folder in try documentFolders(in: archive) {
            for entry in entries(in: folder) {
                switch entry {
                case .placeholder(let original):
                    notDownloaded += 1
                    startDownload(original)

                case .document(let url):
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

                case .ignored:
                    continue
                }
            }
        }
        if notDownloaded > 0 || conflicted > 0 {
            throw StorageSwitchError.sourceNotReady(notDownloaded: notDownloaded, conflicted: conflicted)
        }
    }

    // MARK: Move

    /// Stops at the first document that fails and leaves everything not yet moved in place.
    func migrate(from oldArchive: URL, to newArchive: URL) throws {
        let fileManager = FileManager.default
        let folders = try documentFolders(in: oldArchive)
        let documents = folders
            .flatMap { entries(in: $0) }
            .compactMap { entry -> URL? in
                if case .document(let url) = entry { return url }
                return nil
            }
            .sorted { $0.path < $1.path }

        var moved = 0
        for source in documents {
            do {
                try move(source, relativeTo: oldArchive, to: newArchive)
                moved += 1
            } catch {
                log.error("Failed to move a document", metadata: ["error": "\(LogRedact.describe(error))"])
                throw StorageSwitchError.moveFailed(failedNames: [source.lastPathComponent],
                                                    moved: moved,
                                                    remaining: documents.count - moved)
            }
        }

        for folder in folders {
            pruneEmptyFolders(folder, fileManager: fileManager)
        }
    }

    private func move(_ source: URL, relativeTo oldArchive: URL, to newArchive: URL) throws {
        let fileManager = FileManager.default
        // The enumerator resolves symlinks like /var -> /private/var, so compare resolved paths.
        let rootPath = oldArchive.resolvingSymlinksInPath().path
        let relativePath = String(source.resolvingSymlinksInPath().path.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let wanted = newArchive.appending(path: relativePath, directoryHint: .notDirectory)
        try fileManager.createFolderIfNotExists(wanted.deletingLastPathComponent())

        let data = try Data(contentsOf: source)

        // A leftover of an interrupted run: the identical copy is already there, so only the source is missing to delete.
        let alreadyCopied = fileManager.fileExists(atPath: wanted.path) && (try? Data(contentsOf: wanted)) == data
        if !alreadyCopied {
            let target = DocumentSafety.collisionFree(wanted, exists: ArchiveIndexer.fileOrPlaceholderExists)
            try write(data, target)
            try DocumentSafety.verifyCopy(of: data, at: target)
        }

        if !keepOriginals {
            try fileManager.removeItem(at: source)
        }
    }

    // MARK: Helpers

    private func documentFolders(in archive: URL) throws -> [URL] {
        guard FileManager.default.directoryExists(at: archive) else { return [] }
        // Hidden entries stay visible here; the year and untagged folders are never hidden themselves.
        return try FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants])
            .filter(\.hasDirectoryPath)
            .filter { $0.lastPathComponent.isNumeric || $0.lastPathComponent == "untagged" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Every file below `folder`, hidden ones included: `skipsHiddenFiles` would drop the `.icloud` placeholders.
    private func entries(in folder: URL) -> [Entry] {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants]) else { return [] }
        var result: [Entry] = []
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            result.append(classify(url))
        }
        return result
    }

    private func classify(_ url: URL) -> Entry {
        let name = url.lastPathComponent
        guard name.hasPrefix(".") else { return .document(url) }

        if name.hasSuffix(".icloud"), name.count > ".icloud".count + 1 {
            let original = String(name.dropFirst().dropLast(".icloud".count))
            return .placeholder(original: url.deletingLastPathComponent().appending(path: original, directoryHint: .notDirectory))
        }
        // Other hidden files (.DS_Store, ._*, ...) are no documents and stay where they are, unless
        // they are PDFs: a hidden PDF is still a document.
        return url.pathExtension.lowercased() == "pdf" && !name.hasPrefix("._") ? .document(url) : .ignored
    }

    /// Removes `folder` and its subfolders only when nothing but Finder metadata is left in them.
    @discardableResult
    private func pruneEmptyFolders(_ folder: URL, fileManager: FileManager) -> Bool {
        guard let children = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return false }
        var isEmpty = true
        for child in children {
            if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if !pruneEmptyFolders(child, fileManager: fileManager) { isEmpty = false }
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
