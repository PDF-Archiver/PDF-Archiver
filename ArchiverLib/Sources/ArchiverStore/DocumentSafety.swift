//
//  DocumentSafety.swift
//  ArchiverLib
//

import ArchiverDatabase
import Foundation
import PDFKit.PDFDocument

public enum DocumentSafetyError: Error, Equatable {
    /// The document is only in the cloud, still downloading or outdated locally.
    case notFullyDownloaded
    /// iCloud holds conflicting versions; moving or deleting the file would drop one of them.
    case hasConflictVersions
    case copyVerificationFailed
}

/// Guards that run before a document is read, moved or deleted.
enum DocumentSafety {

    /// Throws unless `url` is a complete local document without unresolved iCloud conflicts.
    /// A file outside iCloud (no download status) always passes the download check.
    static func ensureComplete(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            if ArchiveIndexer.fileOrPlaceholderExists(url) { throw DocumentSafetyError.notFullyDownloaded }
            return
        }
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey])
        try verdict(status: values.ubiquitousItemDownloadingStatus, isDownloading: values.ubiquitousItemIsDownloading ?? false)

        #if os(iOS) || os(macOS)
        if let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !conflicts.isEmpty {
            throw DocumentSafetyError.hasConflictVersions
        }
        #endif
    }

    static func verdict(status: URLUbiquitousItemDownloadingStatus?, isDownloading: Bool) throws {
        guard let status else { return }
        // `.downloaded` means a newer version exists in the cloud: acting on it would drop that one.
        guard status == .current, !isDownloading else { throw DocumentSafetyError.notFullyDownloaded }
    }

    /// `url`, or the same name with `-2`, `-3`, ... in the description (before `__tags`) while taken.
    /// A name is never reused, so a rename can neither replace a document nor fail on a collision.
    static func collisionFree(_ url: URL, exists: (URL) -> Bool) -> URL {
        guard exists(url) else { return url }
        let folder = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let name = url.deletingPathExtension().lastPathComponent
        let parts = name.components(separatedBy: "__")
        var counter = 2
        while true {
            let numbered = ([parts[0] + "-\(counter)"] + parts.dropFirst()).joined(separator: "__")
            let candidate = folder.appendingPathComponent(ext.isEmpty ? numbered : "\(numbered).\(ext)")
            if !exists(candidate) { return candidate }
            counter += 1
        }
    }

    /// Reads `url` back and compares it with `original`; a mismatch removes the copy and throws.
    static func verifyCopy(of original: Data, at url: URL) throws {
        do {
            let copy = try Data(contentsOf: url)
            guard copy == original else { throw DocumentSafetyError.copyVerificationFailed }
            if let pages = PDFDocument(data: original)?.pageCount {
                guard PDFDocument(data: copy)?.pageCount == pages else { throw DocumentSafetyError.copyVerificationFailed }
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
