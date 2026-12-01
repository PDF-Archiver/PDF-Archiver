//
//  DocumentSafetyTests.swift
//  ArchiverLib
//

import Foundation
import Testing

@testable import ArchiverModels

@Suite
struct DocumentSafetyTests {
    private let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @Test
    func aFreeNameIsKept() {
        let url = root.appending(component: "2024-01-01--a__tag.pdf")
        #expect(DocumentSafety.collisionFree(url) { _ in false } == url)
    }

    @Test
    func aTakenNameGetsASuffixInTheDescriptionAndKeepsItsTags() {
        let url = root.appending(component: "2024-01-01--a__tag1_tag2.pdf")
        let taken: Set<URL> = [url, root.appending(component: "2024-01-01--a-2__tag1_tag2.pdf")]

        let result = DocumentSafety.collisionFree(url) { taken.contains($0) }

        #expect(result.lastPathComponent == "2024-01-01--a-3__tag1_tag2.pdf")
    }

    @Test
    func aNameWithoutTagsGetsASuffixBeforeTheExtension() {
        let url = root.appending(component: "scan.pdf")
        #expect(DocumentSafety.collisionFree(url) { $0 == url }.lastPathComponent == "scan-2.pdf")
    }

    @Test(arguments: [DocumentSafety.Use.moveOrDelete, .rewrite])
    func aNotDownloadedStatusIsAlwaysRefused(use: DocumentSafety.Use) {
        #expect(throws: DocumentSafetyError.notFullyDownloaded) {
            try DocumentSafety.verdict(status: .notDownloaded, isDownloading: false, for: use)
        }
    }

    @Test
    func anOutdatedLocalCopyMayBeRenamedOrDeletedButNotRewritten() throws {
        try DocumentSafety.verdict(status: .downloaded, isDownloading: false, for: .moveOrDelete)
        #expect(throws: DocumentSafetyError.notFullyDownloaded) {
            try DocumentSafety.verdict(status: .downloaded, isDownloading: false, for: .rewrite)
        }
    }

    @Test
    func aDownloadInProgressIsRefusedForRewritesEvenIfCurrent() {
        #expect(throws: DocumentSafetyError.notFullyDownloaded) {
            try DocumentSafety.verdict(status: .current, isDownloading: true, for: .rewrite)
        }
    }

    @Test(arguments: [DocumentSafety.Use.moveOrDelete, .rewrite])
    func aCurrentOrNonICloudDocumentPasses(use: DocumentSafety.Use) throws {
        try DocumentSafety.verdict(status: .current, isDownloading: false, for: use)
        try DocumentSafety.verdict(status: nil, isDownloading: false, for: use)
    }

    @Test
    func anEvictedDocumentWithOnlyAPlaceholderIsRefused() throws {
        let url = root.appending(component: "a.pdf")
        try Data().write(to: root.appending(component: ".a.pdf.icloud"))

        #expect(throws: DocumentSafetyError.notFullyDownloaded) {
            try DocumentSafety.ensureAvailable(url, for: .moveOrDelete)
        }
    }

    @Test
    func aLocalDocumentPasses() throws {
        let url = root.appending(component: "a.pdf")
        try Data("x".utf8).write(to: url)
        try DocumentSafety.ensureRewritable(url)
    }

    @Test
    func aCopyThatDiffersIsRemovedAndRefused() throws {
        let url = root.appending(component: "copy.pdf")
        try Data("truncated".utf8).write(to: url)

        #expect(throws: DocumentSafetyError.copyVerificationFailed) {
            try DocumentSafety.verifyCopy(of: Data("the whole document".utf8), at: url)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test
    func anIdenticalCopyPasses() throws {
        let url = root.appending(component: "copy.pdf")
        try Data("same".utf8).write(to: url)
        try DocumentSafety.verifyCopy(of: Data("same".utf8), at: url)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test(arguments: [DocumentSafetyError.notFullyDownloaded, .hasConflictVersions, .copyVerificationFailed])
    func everyRefusalExplainsItselfToTheUser(error: DocumentSafetyError) {
        #expect(error.errorDescription?.isEmpty == false)
        #expect(error.recoverySuggestion?.isEmpty == false)
    }
}
