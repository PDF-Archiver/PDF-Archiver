//
//  DocumentSafety.swift
//  ArchiverLib
//

import Foundation
import PDFKit.PDFDocument

public enum DocumentSafetyError: Error, Equatable {
    /// The document is only in the cloud, still downloading or outdated locally.
    case notFullyDownloaded
    /// iCloud holds conflicting versions; copying the file and deleting the source would drop one of them.
    case hasConflictVersions
    case copyVerificationFailed
}

extension DocumentSafetyError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notFullyDownloaded: String(localized: "The document is not fully downloaded", bundle: #bundle)
        case .hasConflictVersions: String(localized: "The document has conflicting versions in iCloud", bundle: #bundle)
        case .copyVerificationFailed: String(localized: "The copy of the document could not be verified", bundle: #bundle)
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .notFullyDownloaded: String(localized: "The latest version is being downloaded from iCloud. Please try again in a moment.", bundle: #bundle)
        case .hasConflictVersions: String(localized: "The document was not changed so that no version is lost. Resolve the conflict in the Files app or Finder and try again.", bundle: #bundle)
        case .copyVerificationFailed: String(localized: "The original was kept. Please try again.", bundle: #bundle)
        }
    }
}

/// Guards that run before a document is read, moved or deleted.
public enum DocumentSafety {

    /// What is about to happen to a document.
    public enum Use: Sendable {
        /// Rename or delete: the file is moved or removed as a whole, so a local copy that is merely
        /// older than the cloud (`.downloaded`) is fine.
        case moveOrDelete
        /// Bytes are read and written (metadata, OCR, copy between providers): only the current
        /// version may be touched, or a newer one in the cloud would be lost.
        case rewrite
    }

    /// Throws unless `url` is a complete local document for `use`.
    /// A file outside iCloud (no download status) always passes the download check.
    public static func ensureAvailable(_ url: URL, for use: Use) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            if fileOrPlaceholderExists(url) { throw DocumentSafetyError.notFullyDownloaded }
            return
        }
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey])
        try verdict(status: values.ubiquitousItemDownloadingStatus, isDownloading: values.ubiquitousItemIsDownloading ?? false, for: use)
    }

    /// Throws when iCloud holds unresolved conflict versions of `url`.
    public static func ensureNoConflicts(_ url: URL) throws {
        #if os(iOS) || os(macOS)
        if let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !conflicts.isEmpty {
            throw DocumentSafetyError.hasConflictVersions
        }
        #endif
    }

    /// Everything a rewrite in place needs: the current version and no unresolved conflicts.
    public static func ensureRewritable(_ url: URL) throws {
        try ensureAvailable(url, for: .rewrite)
        try ensureNoConflicts(url)
    }

    public static func verdict(status: URLUbiquitousItemDownloadingStatus?, isDownloading: Bool, for use: Use) throws {
        guard let status else { return }
        switch use {
        case .moveOrDelete:
            guard status == .current || status == .downloaded else { throw DocumentSafetyError.notFullyDownloaded }

        case .rewrite:
            // `.downloaded` means a newer version exists in the cloud: writing would drop that one.
            guard status == .current, !isDownloading else { throw DocumentSafetyError.notFullyDownloaded }
        }
    }

    /// `true` for the file itself or its iCloud placeholder `.<filename>.icloud` next to it.
    static func fileOrPlaceholderExists(_ url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
            || FileManager.default.fileExists(atPath: placeholder.path(percentEncoded: false))
    }

    /// `url`, or the same name with `-2`, `-3`, ... in the description (before `__tags`) while taken.
    /// A name is never reused, so a rename can neither replace a document nor fail on a collision.
    public static func collisionFree(_ url: URL, exists: (URL) -> Bool) -> URL {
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
    public static func verifyCopy(of original: Data, at url: URL) throws {
        do {
            let copy = try Data(contentsOf: url, options: .mappedIfSafe)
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
