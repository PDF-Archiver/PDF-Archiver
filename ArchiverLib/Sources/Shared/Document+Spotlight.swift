//
//  Document+Spotlight.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 19.03.26.
//

import ArchiverModels
import CoreSpotlight
import UniformTypeIdentifiers

extension Document {
    /// Builds the `CSSearchableItemAttributeSet` used for Spotlight indexing.
    /// Shared between `SpotlightStoreDependency` (SPM) and `DocumentEntity` (app target).
    /// It describes the document only - no file URL is attached, so Spotlight never opens the file.
    public var searchableAttributes: CSSearchableItemAttributeSet {
        Self.searchableAttributes(id: id, filename: url.lastPathComponent, date: date, specification: specification, tags: tags)
    }

    public static func searchableAttributes(id: Int, filename: String, date: Date, specification: String, tags: Set<String>) -> CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: UTType.pdf)
        attributes.title = specification.isEmpty ? filename : specification
        attributes.contentModificationDate = date
        attributes.keywords = tags.sorted()
        attributes.identifier = "\(id)"
        return attributes
    }
}
