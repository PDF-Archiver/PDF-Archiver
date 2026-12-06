//
//  StorageSwitchError.swift
//  ArchiverLib
//

import Foundation

/// Why switching the storage location was stopped or did not finish cleanly. Unless noted, the old location stays active.
public enum StorageSwitchError: Error, Equatable {
    /// The archive holds documents that are not fully local or have iCloud conflicts; nothing was copied.
    case sourceNotReady(notDownloaded: Int, conflicted: Int)
    /// A document could not be copied; this run's copies were removed again.
    case moveFailed(failedNames: [String], reason: String)
    /// Documents appeared in the old archive while copying; nothing was switched.
    case sourceChanged(count: Int)
    /// Old and new location are the same folder or one lies inside the other.
    case sameOrNestedLocation
    /// The current custom folder cannot be reached, e.g. its drive is not connected.
    case sourceUnreachable
    /// The switch is done, but these documents are still at the old location; they may be newer than their copies.
    case documentsRemainAtOldLocation(count: Int)
    /// Another switch is already running.
    case switchInProgress
    /// The switch was cancelled, e.g. the app ran out of background time; this run's copies were removed.
    case interrupted
    /// No provider serves the document's URL, e.g. it was moved to the new location by a switch that ran meanwhile.
    case documentMoved
}

extension StorageSwitchError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .documentsRemainAtOldLocation:
            String(localized: "The storage location was changed", bundle: #bundle)

        case .switchInProgress:
            String(localized: "The storage location is being changed", bundle: #bundle)

        case .interrupted:
            String(localized: "The storage location was not changed", bundle: #bundle)

        case .documentMoved:
            String(localized: "The document could not be found", bundle: #bundle)

        default:
            String(localized: "The storage location was not changed", bundle: #bundle)
        }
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

        case .moveFailed(let failedNames, let reason):
            let names = failedNames.prefix(5).joined(separator: ", ")
            let rest = failedNames.count - 5
            let shown = rest > 0 ? names + " (+\(rest))" : names
            return String(localized: "These documents could not be moved: \(shown)", bundle: #bundle) + "\n" + reason

        case .sourceChanged(let count):
            return String(localized: "Documents added while copying: \(count)", bundle: #bundle)

        case .sameOrNestedLocation:
            return String(localized: "The new location is the same folder as the current one, or lies inside it.", bundle: #bundle)

        case .sourceUnreachable:
            return String(localized: "The current archive folder cannot be reached. Is its drive connected?", bundle: #bundle)

        case .documentsRemainAtOldLocation(let count):
            return String(localized: "Documents remaining at the old location: \(count)", bundle: #bundle)

        case .switchInProgress:
            return String(localized: "A storage switch is already running.", bundle: #bundle)

        case .documentMoved:
            return String(localized: "The document was moved to the new storage location. Please open it again and save.", bundle: #bundle)

        case .interrupted:
            return String(localized: "The switch was interrupted, for example because the app ran out of background time.", bundle: #bundle)
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .sourceNotReady(_, let conflicted):
            if conflicted > 0 {
                return String(localized: "Downloads were started. Resolve the conflicts in the Files app or Finder, wait until all documents are downloaded and try again.", bundle: #bundle)
            }
            return String(localized: "Downloads were started. Try again when all documents are downloaded.", bundle: #bundle)

        case .moveFailed, .sourceChanged, .interrupted:
            return String(localized: "The old storage location stays active and every document is still there. Please try again.", bundle: #bundle)

        case .documentMoved:
            return nil

        case .sameOrNestedLocation:
            return String(localized: "Choose a different folder.", bundle: #bundle)

        case .sourceUnreachable:
            return String(localized: "Connect the drive or choose another location in the Settings first.", bundle: #bundle)

        case .documentsRemainAtOldLocation:
            return String(localized: "Check these documents and move them into the archive before you delete anything at the old location.", bundle: #bundle)

        case .switchInProgress:
            return String(localized: "Please try again in a moment.", bundle: #bundle)
        }
    }
}
