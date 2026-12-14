//
//  QueryTests.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 06.09.26.
//

import ArchiverModels
import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing

@testable import ArchiverDatabase

@Suite(.dependencies {
    try $0.bootstrapDatabase()
    try $0.defaultDatabase.write { db in
        try db.seed {
            Document(id: -1, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-01-01--invoice__bill_work.pdf"), date: seedDate(2024), specification: "invoice", tags: ["bill", "work"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
            Document(id: -2, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-02-01--receipt__bill.pdf"), date: seedDate(2024), specification: "receipt", tags: ["bill"], isTagged: true, sizeInBytes: 20, downloadStatus: 1)
            Document(id: -3, rootKey: "test", url: URL(filePath: "/Archive/2023/2023-05-01--invoice__work.pdf"), date: seedDate(2023), specification: "invoice", tags: ["work"], isTagged: true, sizeInBytes: 30, downloadStatus: 1)
            Document(id: -4, rootKey: "test", url: URL(filePath: "/Archive/untagged/scan.pdf"), date: seedDate(2024), specification: "scan", tags: [], isTagged: false, sizeInBytes: 40, downloadStatus: 0)
            DocumentTag(documentID: -1, tag: "bill")
            DocumentTag(documentID: -1, tag: "work")
            DocumentTag(documentID: -2, tag: "bill")
            DocumentTag(documentID: -3, tag: "work")
            DocumentIndexState(documentID: -1, sourceSize: 10, sourceModificationDate: nil, indexedAt: seedDate(2024), outcome: .indexed, characterCount: 100, extractorVersion: 1)
            DocumentIndexState(documentID: -2, sourceSize: 20, sourceModificationDate: nil, indexedAt: seedDate(2024), outcome: .failed, characterCount: 0, extractorVersion: 1)
            DocumentIndexState(documentID: -3, sourceSize: 30, sourceModificationDate: nil, indexedAt: seedDate(2024), outcome: .noText, characterCount: 0, extractorVersion: 1)
            DocumentIndexState(documentID: -4, sourceSize: 40, sourceModificationDate: nil, indexedAt: seedDate(2024), outcome: .unreadable, characterCount: 0, extractorVersion: 1)
        }
    }
})
struct QueryTests {
    @Test
    func theListHoldsOnlyTaggedDocuments() async throws {
        let ids = try await Self.listIDs(tokens: [])

        #expect(Set(ids) == [-1, -2, -3])
    }

    @Test
    func aTagTokenFiltersByTag() async throws {
        #expect(Set(try await Self.listIDs(tokens: [.tag("work")])) == [-1, -3])
    }

    @Test
    func aYearTokenFiltersByTheStoredYear() async throws {
        #expect(Set(try await Self.listIDs(tokens: [.year(2023)])) == [-3])
    }

    @Test
    func aTextTokenMatchesTheFilename() async throws {
        #expect(Set(try await Self.listIDs(tokens: [.text("receipt")])) == [-2])
    }

    @Test
    func tokensCombineWithAnd() async throws {
        #expect(try await Self.listIDs(tokens: [.tag("work"), .year(2024)]) == [-1])
    }

    @Test
    func aTextTokenTreatsWildcardsLiterally() async throws {
        // A raw `%` would otherwise match every filename.
        #expect(try await Self.listIDs(tokens: [.text("%")]).isEmpty)
    }

    @Test
    func anIndexFailedTokenFindsTheFailedDocuments() async throws {
        #expect(try await Self.listIDs(tokens: [.indexFailed]) == [-2])
    }

    /// The settings screen counts the inbox too, so the list it opens has to show it as well.
    @Test
    func aWithoutTextTokenIncludesTheInbox() async throws {
        #expect(Set(try await Self.listIDs(tokens: [.withoutText])) == [-3, -4])
    }

    @Test
    func aWithoutTextTokenCombinesWithOtherTokens() async throws {
        #expect(try await Self.listIDs(tokens: [.withoutText, .year(2023)]) == [-3])
    }

    @Test
    func theListIsNeverCapped() async throws {
        @Dependency(\.defaultDatabase) var database
        try await database.write { db in
            let extras = (1...250).map { index in
                Document(id: -1000 - index, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-01-01--bulk\(index)__bill.pdf"), date: seedDate(2024), specification: "bulk\(index)", tags: ["bill"], isTagged: true, sizeInBytes: 1, downloadStatus: 1)
            }
            try Document.insert { extras }.execute(db)
        }

        #expect(try await Self.listIDs(tokens: []).count == 253)
    }

    @Test
    func tagCountsAreOrderedByUsage() async throws {
        @Dependency(\.defaultDatabase) var database
        let usage = try await database.read { db in
            try DocumentTag.counts(limit: 10).fetchAll(db)
        }

        #expect(usage.map(\.tag) == ["bill", "work"])
        #expect(usage.map(\.count) == [2, 2])
    }

    @Test
    func tagCountsCanBeNarrowedToAPrefix() async throws {
        @Dependency(\.defaultDatabase) var database
        let usage = try await database.read { db in
            try DocumentTag.counts(prefix: "wo", limit: 10).fetchAll(db)
        }

        #expect(usage.map(\.tag) == ["work"])
    }

    @Test
    func cooccurringTagsExcludeTheGivenOnes() async throws {
        @Dependency(\.defaultDatabase) var database
        let usage = try await database.read { db in
            try DocumentTag.cooccurring(with: ["bill"], limit: 10).fetchAll(db)
        }

        #expect(usage.map(\.tag) == ["work"])
    }

    @Test
    func cooccurringTagsCountOnlyDocumentsCarryingTheGivenOnes() async throws {
        @Dependency(\.defaultDatabase) var database
        let usage = try await database.read { db in
            try DocumentTag.cooccurring(with: ["bill"], limit: 10).fetchAll(db)
        }

        #expect(usage.map(\.count) == [1])
    }

    @Test
    func yearCountsCanExcludeTheInbox() async throws {
        @Dependency(\.defaultDatabase) var database
        let all = try await database.read { db in
            try Document.yearCounts(taggedOnly: false).fetchAll(db)
        }
        let taggedOnly = try await database.read { db in
            try Document.yearCounts(taggedOnly: true).fetchAll(db)
        }

        #expect(all.first { $0.year == 2024 }?.count == 3)
        #expect(taggedOnly.first { $0.year == 2024 }?.count == 2)
    }

    @Test
    func theUntaggedCountCountsTheInbox() async throws {
        @Dependency(\.defaultDatabase) var database
        let count = try await database.read { db in
            try Document.untaggedCount.fetchOne(db)
        }

        #expect(count == 1)
    }

    // MARK: - Helpers

    private static func listIDs(tokens: [SearchToken]) async throws -> [Document.ID] {
        @Dependency(\.defaultDatabase) var database
        return try await database.read { db in
            try Document.list(tokens: tokens).fetchAll(db).map(\.id)
        }
    }
}

private func seedDate(_ year: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar.date(from: DateComponents(year: year, month: 6, day: 1)) ?? .distantPast
}

@Suite(.dependencies {
    try $0.bootstrapDatabase()
    try $0.defaultDatabase.write { db in
        try db.seed {
            Document(id: -1, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-01-01--rechnung__bill.pdf"), date: seedDate(2024), specification: "rechnung", tags: ["bill"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
            Document(id: -2, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-02-01--strom__energy.pdf"), date: seedDate(2024), specification: "strom", tags: ["energy"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
            Document(id: -3, rootKey: "test", url: URL(filePath: "/Archive/2023/2023-01-01--miete__home.pdf"), date: seedDate(2023), specification: "miete", tags: ["home"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
            Document(id: -4, rootKey: "test", url: URL(filePath: "/Archive/untagged/scan.pdf"), date: seedDate(2024), specification: "scan", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
            DocumentTag(documentID: -1, tag: "bill")
            DocumentTag(documentID: -2, tag: "energy")
            DocumentTag(documentID: -3, tag: "home")
            DocumentText(rowid: -2, body: "Sehr geehrte Damen und Herren, Ihre Rechnung für Müller GmbH liegt bei.")
            DocumentText(rowid: -3, body: "Mietvertrag über die Wohnung in der Beispielstraße.")
            DocumentIndexState(documentID: -4, sourceSize: 10, sourceModificationDate: nil, indexedAt: seedDate(2024), outcome: .noText, characterCount: 0, extractorVersion: 1)
        }
    }
})
struct RankedSearchTests {
    @Test
    func aFilenameHitRanksBeforeAContentHit() async throws {
        let rows = try await Self.search(text: "rechnung")

        #expect(rows.map(\.id) == [-1, -2])
        #expect(rows[0].isFilenameHit)
        #expect(!rows[1].isFilenameHit)
    }

    @Test
    func aFilenameOnlyHitSurvivesAnActiveContentSearch() async throws {
        let rows = try await Self.search(text: "rechnung")

        // The DSL's `leftJoin(statement)` would have turned this into an inner filter and lost -1.
        #expect(rows.contains { $0.id == -1 })
    }

    @Test
    func aContentHitCarriesASnippet() async throws {
        let rows = try await Self.search(text: "rechnung")

        let contentHit = try #require(rows.first { $0.id == -2 })
        let snippet = try #require(contentHit.snippet)
        #expect(snippet.contains(Document.snippetOpenMarker))
        #expect(snippet.contains("Rechnung"))
    }

    @Test
    func withoutPremiumOnlyFilenamesMatch() async throws {
        let rows = try await Self.search(text: "rechnung", includesContent: false)

        #expect(rows.map(\.id) == [-1])
    }

    @Test
    func aPrefixOfTwoCharactersMatchesContent() async throws {
        #expect(try await Self.search(text: "re").map(\.id).contains(-2))
    }

    @Test
    func aSingleCharacterSearchesFilenamesOnly() async throws {
        let rows = try await Self.search(text: "r")

        #expect(!rows.isEmpty)
        #expect(rows.filter { !$0.isFilenameHit }.isEmpty)
        #expect(rows.allSatisfy { $0.snippet == nil })
    }

    @Test
    func diacriticsAreFolded() async throws {
        #expect(try await Self.search(text: "muller").map(\.id) == [-2])
        #expect(try await Self.search(text: "müller").map(\.id) == [-2])
    }

    @Test
    func tokensNarrowARankedSearch() async throws {
        let rows = try await Self.search(text: "rechnung", tokens: [.tag("energy")])

        #expect(rows.map(\.id) == [-2])
    }

    @Test
    func aYearTokenNarrowsARankedSearch() async throws {
        let rows = try await Self.search(text: "wohnung", tokens: [.year(2023)])

        #expect(rows.map(\.id) == [-3])
    }

    @Test
    func hostileInputDoesNotThrow() async throws {
        for text in ["\"", "-", "OR", "a\"b", "foo -bar", "NOT rechnung", "col:umn", "*", "((", "a AND"] {
            _ = try await Self.search(text: text)
        }
    }

    static let adversarialInputs = [
        "", " ", "  ", "\"", "\"\"", "\"\"\"", "--", "**", "*a", "a*", "^", "^a", "+", "NEAR(a b)", "NEAR", "a:b", ":",
        "{a b}", "(", ")", "()", "a OR", "OR", "AND", "NOT", "%", "_", "\\", "'", "';DROP TABLE documents;--",
        "a\nb", "\t", "\u{0}", "a\u{0}b", "\u{2}", "\u{3}", "📄", "📄📄", "👨‍👩‍👧", "e\u{301}", "ß", "İ", "Ⅻ", "١٢٣",
        "\u{FFFF}", "\u{200B}", "\u{FEFF}", "中文", String(repeating: "a", count: 5_000), String(repeating: "\" ", count: 500),
        "rechnung \"", "2024", "-2024", "re*chnung", "re\"chnung", "re-chnung", "re:chnung"
    ]

    @Test(arguments: adversarialInputs, [true, false])
    func adversarialInputNeitherThrowsNorTraps(text: String, includesContent: Bool) async throws {
        _ = try await Self.search(text: text, includesContent: includesContent)
        _ = try await Self.search(text: text, tokens: [.text(text), .tag(text), .year(0)], includesContent: includesContent)
    }

    /// SQLite flattens a `MATCH` subquery under a left join into the join loop, which reruns the full
    /// text search once per document: 19 s for "rech" over 5,000 documents instead of 10 ms.
    @Test(arguments: ["rech", "rechnung strom"])
    func theContentSearchRunsOncePerQueryNotOncePerDocument(text: String) async throws {
        @Dependency(\.defaultDatabase) var database
        let query = ArchiveSearchQuery(text: text, tokens: [], includesContent: true)
        let plan = try await database.read { db in
            try SQLQueryExpression(QueryFragment("EXPLAIN QUERY PLAN ") + Document.rankedSearch(query).query,
                                   as: QueryPlanStep.self)
                .fetchAll(db)
        }

        let perDocumentSearches = plan.filter { $0.detail.contains("VIRTUAL TABLE") && $0.detail.contains("LEFT-JOIN") }
        #expect(perDocumentSearches.isEmpty, "\(plan.map(\.detail))")
    }

    @Test
    func aNulCharacterStillFindsContent() async throws {
        #expect(try await Self.search(text: "rech\u{0}nung").map(\.id).contains(-2))
    }

    @Test(arguments: adversarialInputs)
    func adversarialTokensAndTagPrefixesDoNotThrow(text: String) async throws {
        @Dependency(\.defaultDatabase) var database
        try await database.read { db in
            _ = try Document.list(tokens: [.text(text), .tag(text)]).fetchAll(db)
            _ = try DocumentTag.counts(prefix: text, limit: 10).fetchAll(db)
            _ = try DocumentTag.cooccurring(with: [text], limit: 10).fetchAll(db)
        }
    }

    @Test
    func theInboxNeverAppears() async throws {
        #expect(try await Self.search(text: "scan").isEmpty)
    }

    @Test
    func anIndexStateTokenSearchesTheInboxToo() async throws {
        #expect(try await Self.search(text: "scan", tokens: [.withoutText]).map(\.id) == [-4])
    }

    @Test
    func theResultListIsCapped() async throws {
        @Dependency(\.defaultDatabase) var database
        try await database.write { db in
            let extras = (1...250).map { index in
                Document(id: -1000 - index, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-01-01--rechnung\(index)__bill.pdf"), date: seedDate(2024), specification: "rechnung\(index)", tags: ["bill"], isTagged: true, sizeInBytes: 1, downloadStatus: 1)
            }
            try Document.insert { extras }.execute(db)
        }

        #expect(try await Self.search(text: "rechnung").count == Document.resultLimit)
    }

    private static func search(text: String,
                               tokens: [SearchToken] = [],
                               includesContent: Bool = true) async throws -> [ArchiveSearchRow] {
        @Dependency(\.defaultDatabase) var database
        let query = ArchiveSearchQuery(text: text, tokens: tokens, includesContent: includesContent)
        return try await database.read { db in
            try Document.rankedSearch(query).fetchAll(db)
        }
    }
}

@Suite(.dependencies {
    try $0.bootstrapDatabase()
    try $0.defaultDatabase.write { db in
        try db.seed {
            Document(id: -1, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-01-01--stadtwerke-strom__energie.pdf"), date: seedDate(2024), specification: "stadtwerke-strom", tags: ["energie"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
            Document(id: -2, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-02-01--miete__wohnung.pdf"), date: seedDate(2024), specification: "miete", tags: ["wohnung"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
            Document(id: -3, rootKey: "test", url: URL(filePath: "/Archive/untagged/scan.pdf"), date: seedDate(2024), specification: "", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
            DocumentText(rowid: -1, body: "Stadtwerke Musterstadt Rechnung Stromabrechnung Zaehlernummer 12345")
            DocumentText(rowid: -2, body: "Mietvertrag Wohnung Musterstrasse")
            DocumentText(rowid: -3, body: "Stadtwerke Musterstadt Rechnung Stromabrechnung Zaehlernummer 12345")
        }
    }
})
struct NeighboursQueryTests {
    @Test
    func theBestTextualMatchRanksFirst() async throws {
        let rows = try await Self.neighbours(matching: "Stadtwerke Stromabrechnung", excluding: nil)

        #expect(rows.first?.document.id == -1)
    }

    @Test
    func selfRetrievalIsExcluded() async throws {
        // -1's own text is the query - without exclusion it would be its own best neighbour.
        let rows = try await Self.neighbours(matching: "Stadtwerke Musterstadt Rechnung Stromabrechnung Zaehlernummer 12345",
                                             excluding: -1)

        #expect(rows.isEmpty)
    }

    @Test
    func untaggedDocumentsNeverAppear() async throws {
        // -3 carries the same text as -1 but is untagged, so it must never surface as a neighbour.
        let rows = try await Self.neighbours(matching: "Stadtwerke Stromabrechnung", excluding: nil)

        #expect(!rows.contains { $0.document.id == -3 })
    }

    @Test
    func matchingAnyTermFindsBothDocuments() async throws {
        // OR, unlike the search field's implicit AND: neither document contains every query word.
        let rows = try await Self.neighbours(matching: "stadtwerke wohnung", excluding: nil)

        #expect(Set(rows.map(\.document.id)) == [-1, -2])
    }

    @Test
    func noUsableTermProducesNoQuery() {
        #expect(DocumentText.orQuery(from: "a") == nil)
        #expect(DocumentText.orQuery(from: "") == nil)
    }

    // 13 of 1911 real documents carry a U+0000 inside a term. FTS5 reads it as the end of the
    // quoted string and rejects the whole query, so the document gets no neighbours at all.
    @Test
    func controlCharactersSeparateTerms() throws {
        let query = try #require(DocumentText.orQuery(from: "Invoice IN\u{0}56998332"))

        #expect(query.contains("\"IN\""))
        #expect(query.contains("\"56998332\""))
        #expect(!query.contains("\u{0}"))
    }

    private static func neighbours(matching text: String, excluding documentID: Document.ID?, limit: Int = 5) async throws -> [DocumentNeighbour] {
        @Dependency(\.defaultDatabase) var database
        guard let ftsQuery = DocumentText.orQuery(from: text) else { return [] }
        return try await database.read { db in
            try Document.neighbours(matchingFTSQuery: ftsQuery, excluding: documentID, limit: limit).fetchAll(db)
        }
    }
}

@Suite(.dependencies {
    try $0.bootstrapDatabase()
    try $0.defaultDatabase.write { db in
        try db.seed {
            Document(id: -1, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-01-01--police__versicherung.pdf"), date: seedDate(2024), specification: "police", tags: ["versicherung"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
            DocumentText(rowid: -1, body: "Versicherungsschein IN\u{0}56998332 Police")
        }
    }
})
struct NeighboursControlCharacterTests {
    @Test
    func aDocumentWhoseTextCarriesANulByteStillRetrieves() async throws {
        @Dependency(\.defaultDatabase) var database
        let ftsQuery = try #require(DocumentText.orQuery(from: "Versicherungsschein IN\u{0}56998332 Police"))

        let rows = try await database.read { db in
            try Document.neighbours(matchingFTSQuery: ftsQuery, excluding: nil, limit: 5).fetchAll(db)
        }

        #expect(rows.map(\.document.id) == [-1])
    }
}

@Suite(.dependencies {
    try $0.bootstrapDatabase()
    try $0.defaultDatabase.write { db in
        try db.seed {
            Document(id: -1, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-01-01--a__x.pdf"), date: seedDate(2024), specification: "a", tags: ["x"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
            Document(id: -2, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-02-01--b__y.pdf"), date: seedDate(2024), specification: "b", tags: ["y"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
            Document(id: -3, rootKey: "test", url: URL(filePath: "/Archive/untagged/scan.pdf"), date: seedDate(2024), specification: "", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
            DocumentFeaturePrint(documentID: -1, encodedObservation: Data([1, 2, 3]), revision: 1, createdAt: seedDate(2024))
            DocumentFeaturePrint(documentID: -2, encodedObservation: Data([4, 5, 6]), revision: 1, createdAt: seedDate(2024))
            DocumentFeaturePrint(documentID: -3, encodedObservation: Data([7, 8, 9]), revision: 1, createdAt: seedDate(2024))
        }
    }
})
struct DocumentFeaturePrintQueryTests {
    @Test
    func onlyTaggedDocumentsAreReturned() async throws {
        @Dependency(\.defaultDatabase) var database
        let rows = try await database.read { db in
            try DocumentFeaturePrint.taggedRows(excluding: nil).fetchAll(db)
        }

        #expect(Set(rows.map(\.document.id)) == [-1, -2])
    }

    @Test
    func theExcludedDocumentIsOmitted() async throws {
        @Dependency(\.defaultDatabase) var database
        let rows = try await database.read { db in
            try DocumentFeaturePrint.taggedRows(excluding: -1).fetchAll(db)
        }

        #expect(rows.map(\.document.id) == [-2])
    }

    @Test
    func theEncodedObservationAndRevisionRoundTrip() async throws {
        @Dependency(\.defaultDatabase) var database
        let rows = try await database.read { db in
            try DocumentFeaturePrint.taggedRows(excluding: nil).fetchAll(db)
        }

        let row = try #require(rows.first { $0.document.id == -1 })
        #expect(row.encodedObservation == Data([1, 2, 3]))
        #expect(row.revision == 1)
    }
}

/// One row of `EXPLAIN QUERY PLAN`.
@Selection
private struct QueryPlanStep {
    let id: Int
    let parent: Int
    let notused: Int
    let detail: String
}
