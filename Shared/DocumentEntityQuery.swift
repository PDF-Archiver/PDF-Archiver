//
//  DocumentEntityQuery.swift
//  PDFArchiver
//
//  Created by Julian Kahnert on 19.03.26.
//

import AppIntents
import ArchiverDatabase
import ArchiverModels
import Foundation

/// Provides entity lookup and search for DocumentEntity used by Shortcuts and Siri.
///
/// Reads the SQLite read model, read-only.
public struct DocumentEntityQuery: EntityQuery {
    public init() {}

    public func entities(for identifiers: [DocumentEntity.ID]) async throws -> [DocumentEntity] {
        try await DocumentLookup.documents(ids: identifiers).map { DocumentEntity(document: $0) }
    }

    public func suggestedEntities() async throws -> [DocumentEntity] {
        try await DocumentLookup.suggested().map { DocumentEntity(document: $0) }
    }
}

extension DocumentEntityQuery: EntityStringQuery {
    public func entities(matching string: String) async throws -> [DocumentEntity] {
        try await DocumentLookup.matching(string).map { DocumentEntity(document: $0) }
    }
}
