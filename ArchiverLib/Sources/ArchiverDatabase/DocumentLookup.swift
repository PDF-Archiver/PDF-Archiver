//
//  DocumentLookup.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 01.12.26.
//

import ArchiverModels
import Dependencies
import Foundation
import GRDB
import SQLiteData

/// Read-only document lookups for App Intents, which live in the app target.
public enum DocumentLookup {
    public static func documents(ids: [Document.ID]) async throws -> [Document] {
        @Dependency(\.defaultDatabase) var database
        return try await database.read { db in
            try ids.compactMap { try Document.find($0).fetchOne(db) }
        }
    }

    public static func suggested(limit: Int = 20) async throws -> [Document] {
        @Dependency(\.defaultDatabase) var database
        return try await database.read { db in
            try Document.where(\.isTagged).order { $0.date.desc() }.limit(limit).fetchAll(db)
        }
    }

    public static func matching(_ text: String, limit: Int = 50) async throws -> [Document] {
        @Dependency(\.defaultDatabase) var database
        let pattern = "%\(Document.escapedForLike(text))%"
        return try await database.read { db in
            try Document.where { $0.filename.like(pattern, escape: "\\") }
                .order { $0.date.desc() }
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Every tagged document, again after each change; newest value only, so a busy reconcile
    /// does not queue up work.
    public static func taggedDocumentChanges() -> AsyncValueObservation<[Document]> {
        @Dependency(\.defaultDatabase) var database
        return ValueObservation
            .tracking { db in try Document.where(\.isTagged).fetchAll(db) }
            .values(in: database, bufferingPolicy: .bufferingNewest(1))
    }
}
