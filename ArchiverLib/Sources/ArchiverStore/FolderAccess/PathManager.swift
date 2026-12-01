//
//  PathManager.swift
//  
//
//  Created by Julian Kahnert on 16.11.20.
//

import ArchiverModels
import Foundation
import Logging
import Shared
import Sharing

private enum PathError: Error {
    case iCloudDriveNotFound
}

extension PathError: LogSafeError {
    var logDescription: String { "\(self)" }
}

/// Get the "correct" path for the archive
///
/// Use the stored path if possible or choose an OS specific path otherwise.
extension Optional where Wrapped == StorageType {
    public func getPath() -> StorageType {
        if let self {
            return self
        } else if FileManager.default.isICloudDriveAvailable {
            return .iCloudDrive
        } else {
            #if os(macOS)
            return .local(FileManager.default.documentsDirectoryURL.appendingPathComponent("PDFArchiver"))
            #else
            return .appContainer
            #endif
        }
    }
}

/// An actor, not main-actor isolated: it touches no UI, and a storage switch moves whole year folders.
actor PathManager: Log {

    static let shared = PathManager()

    @Shared private(set) var archivePathType: StorageType?

    private let fileManager = FileManager.default
    /// Runs before anything is copied: a path that cannot be stored must not lead to deleted sources.
    private let prepareTarget: @Sendable (StorageType) throws -> Void

    private init() {
        _archivePathType = Shared(.archivePathType)
        prepareTarget = ensureStorableAsArchive
    }

    /// Tests pass their own storage so the persisted setting stays untouched.
    init(archivePathType: Shared<StorageType?>, prepareTarget: @escaping @Sendable (StorageType) throws -> Void = ensureStorableAsArchive) {
        _archivePathType = archivePathType
        self.prepareTarget = prepareTarget
    }

    func getArchiveUrl() throws -> URL {
        let archiveURL = try archivePathType.getPath().getArchiveUrl()
        try FileManager.default.createFolderIfNotExists(archiveURL)
        return archiveURL
    }

    func getUntaggedUrl() throws -> URL {
        let untaggedURL = try getArchiveUrl().appendingPathComponent("untagged")
        try FileManager.default.createFolderIfNotExists(untaggedURL)
        return untaggedURL
    }

    /// - Returns: the old-to-new URL of every document the switch moved.
    @discardableResult
    func setArchiveUrl(with type: StorageType) throws -> [String: URL] {
        if type == .iCloudDrive {
            guard fileManager.iCloudDriveURL != nil else { throw PathError.iCloudDriveNotFound }
        }

        log.debug("Setting new archive type.", metadata: ["type": "\(type)"])

        let newArchiveUrl = try type.getArchiveUrl()
        let oldArchiveUrl = try archivePathType.getPath().getArchiveUrl()

        // A custom folder that is gone (drive not connected) must not be replaced by an empty archive.
        if case .local(let url)? = archivePathType, !fileManager.directoryExists(at: url) {
            throw StorageSwitchError.sourceUnreachable
        }

        guard newArchiveUrl != oldArchiveUrl else {
            log.errorAndAssert("Old and new archive url should be different", metadata: ["newArchiveUrl": "\(LogRedact.shape(newArchiveUrl))"])
            return [:]
        }

        try StorageMigration.ensureDistinct(old: oldArchiveUrl, new: newArchiveUrl)

        // The old archive stays active unless every document is verified at the new location.
        let migration = StorageMigration()
        try migration.preflight(archive: oldArchiveUrl)
        try fileManager.createFolderIfNotExists(newArchiveUrl)
        try prepareTarget(type)
        do { try Task.checkCancellation() } catch { throw StorageSwitchError.interrupted }
        let outcome: StorageMigration.Outcome
        do {
            outcome = try migration.migrate(from: oldArchiveUrl, to: newArchiveUrl) {
                self.$archivePathType.withLock { $0 = type }
            }
        } catch is CancellationError {
            throw StorageSwitchError.interrupted
        }
        if outcome.remaining > 0 {
            NotificationCenter.default.postAlert(StorageSwitchError.documentsRemainAtOldLocation(count: outcome.remaining))
        }
        return outcome.moved
    }
}

extension StorageType {
    func getArchiveUrl() throws -> URL {
        switch self {
        case .iCloudDrive:
            guard let url = FileManager.default.iCloudDriveURL else {
                throw PathError.iCloudDriveNotFound
            }
            return url

#if os(iOS)
        case .appContainer:
            return FileManager.default.appContainerURL
#endif

        case .local(let url):
            return url
        }
    }
}
