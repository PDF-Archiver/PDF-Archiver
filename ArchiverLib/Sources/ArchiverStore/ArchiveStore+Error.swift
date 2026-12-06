//
//  ArchiveStore+Error.swift
//  
//
//  Created by Julian Kahnert on 22.08.20.
//

import ArchiverModels
import Foundation

extension ArchiveStore {
    enum Error: Swift.Error {
        case providerNotFound
    }
}

extension ArchiveStore.Error: LogSafeError {
    var logDescription: String { "\(self)" }
}

extension ArchiveStore.Error: LocalizedError {
    var errorDescription: String? { StorageSwitchError.documentMoved.errorDescription }
    var failureReason: String? { StorageSwitchError.documentMoved.failureReason }
    var recoverySuggestion: String? { StorageSwitchError.documentMoved.recoverySuggestion }
}
