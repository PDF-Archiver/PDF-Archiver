//
//  StorageSwitchError.swift
//  ArchiverLib
//

import Foundation

/// Why switching the storage location was stopped. In both cases the old location stays active.
public enum StorageSwitchError: Error, Equatable {
    /// The archive holds documents that are not fully local or have iCloud conflicts; nothing was moved.
    case sourceNotReady(notDownloaded: Int, conflicted: Int)
    /// A document could not be moved; `moved` documents are already at the new location, `remaining` were left in place.
    case moveFailed(failedNames: [String], moved: Int, remaining: Int)
}

extension StorageSwitchError: LocalizedError {
    public var errorDescription: String? {
        String(localized: "The storage location was not changed", bundle: #bundle)
    }

    public var failureReason: String? {
        switch self {
        case .sourceNotReady(let notDownloaded, let conflicted):
            var lines: [String] = []
            if notDownloaded > 0 {
                lines.append(String(localized: "Documents not fully downloaded: \(notDownloaded)", bundle: #bundle))
            }
            if conflicted > 0 {
                lines.append(String(localized: "Documents with conflicting versions: \(conflicted)", bundle: #bundle))
            }
            return lines.joined(separator: "\n")

        case .moveFailed(let failedNames, _, _):
            let shown = failedNames.prefix(5).joined(separator: ", ")
            let rest = failedNames.count - 5
            let names = rest > 0 ? shown + " (+\(rest))" : shown
            return String(localized: "These documents could not be moved: \(names)", bundle: #bundle)
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .sourceNotReady(_, let conflicted):
            if conflicted > 0 {
                return String(localized: "Downloads were started. Resolve the conflicts in the Files app or Finder, wait until all documents are downloaded and try again.", bundle: #bundle)
            }
            return String(localized: "Downloads were started. Try again when all documents are downloaded.", bundle: #bundle)

        case .moveFailed(_, let moved, let remaining):
            return String(localized: "The old storage location stays active and nothing was deleted. \(moved) documents were already moved and \(remaining) are still in place; trying again moves the rest.", bundle: #bundle)
        }
    }
}
